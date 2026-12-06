import base64
import os
import uuid
from datetime import timedelta
from unittest import mock

from django.core.management import call_command
from django.db import DatabaseError
from django.test import TestCase, override_settings
from django.utils import timezone
from rest_framework.test import APIClient

from .models import Device, Server, VpnSession


def wg_public_key():
    """Открытый ключ WireGuard: 32 байта base64. Закрытый ключ на сервер не уходит."""
    return base64.b64encode(os.urandom(32)).decode()


@override_settings(PILOT_TRIAL_ENABLED=True, PILOT_TRIAL_MINUTES=30)
class PilotTrialTests(TestCase):
    def setUp(self):
        self.server = Server.objects.create(
            name="kg-bish-1", region_code="kg", country="Kyrgyzstan", city="Bishkek",
            endpoint="203.0.113.10", supported_protocols=["wireguard"], status="active",
            wireguard_server_public_key="A" * 43 + "=", address_pool_cidr="10.66.0.0/24",
            dns_servers=["1.1.1.1"],
        )
        self.client = APIClient()
        r = self.client.post("/api/v1/devices/", {
            "device_identifier": uuid.uuid4().hex, "platform": "android", "app_version": "0.1.0",
        }, format="json")
        self.assertEqual(r.status_code, 201)
        self.device_id = r.data["id"]
        self.client.credentials(HTTP_X_DEVICE_ID=self.device_id, HTTP_X_DEVICE_TOKEN=r.data["device_token"])

    def new_session(self):
        return self.client.post("/api/v1/sessions/", {
            "device_id": self.device_id, "server_id": str(self.server.id), "protocol": "wireguard",
            "client_public_key": wg_public_key(), "idempotency_key": str(uuid.uuid4()),
        }, format="json")

    def test_free_session_without_ad_gets_tunnel_ip(self):
        r = self.new_session()
        self.assertEqual(r.status_code, 201, r.data)
        self.assertEqual(r.data["configuration"]["internal_ip"], "10.66.0.2")
        self.assertIsNotNone(Device.objects.get(pk=self.device_id).trial_started_at)

    def test_reconnect_inside_window_gets_new_ip(self):
        first = self.new_session()
        self.client.delete(f"/api/v1/sessions/{first.data['id']}/")
        second = self.new_session()
        self.assertEqual(second.status_code, 201)
        self.assertNotEqual(second.data["configuration"]["internal_ip"],
                            first.data["configuration"]["internal_ip"])

    def test_second_trial_after_window_is_refused(self):
        self.new_session()
        Device.objects.filter(pk=self.device_id).update(
            trial_started_at=timezone.now() - timedelta(minutes=31))
        r = self.new_session()
        self.assertEqual(r.status_code, 403)
        self.assertEqual(r.data["code"], "TRIAL_EXISTS")

    def test_maintenance_revokes_sessions_when_window_ends(self):
        r = self.new_session()
        past = timezone.now() - timedelta(minutes=31)
        Device.objects.filter(pk=self.device_id).update(trial_started_at=past)
        VpnSession.objects.filter(pk=r.data["id"]).update(started_at=past, last_heartbeat_at=timezone.now())
        call_command("run_maintenance", stdout=open(os.devnull, "w"))
        s = VpnSession.objects.get(pk=r.data["id"])
        self.assertEqual(s.status, VpnSession.Status.REVOKE_PENDING)

    @override_settings(PILOT_TRIAL_ENABLED=False)
    def test_without_pilot_mode_ad_is_still_required(self):
        r = self.new_session()
        self.assertEqual(r.status_code, 403)

    def test_parallel_ip_allocation_unique(self):
        ips = {self.new_session().data["configuration"]["internal_ip"] for _ in range(3)}
        self.assertEqual(len(ips), 3)


class HealthTests(TestCase):
    def test_live_does_not_touch_db(self):
        with mock.patch("django.db.backends.utils.CursorWrapper.execute", side_effect=DatabaseError):
            r = APIClient().get("/api/v1/health/live")
        self.assertEqual(r.status_code, 200)

    def test_ready_ok_and_fails_closed_without_secrets(self):
        self.assertEqual(APIClient().get("/api/v1/health/ready").status_code, 200)
        with mock.patch("django.db.backends.utils.CursorWrapper.execute", side_effect=DatabaseError):
            r = APIClient().get("/api/v1/health/ready")
        self.assertEqual(r.status_code, 503)
        body = r.content.decode()
        for secret in ("PASSWORD", "postgres", "SECRET"):
            self.assertNotIn(secret, body)

    @override_settings(CORS_MONITOR_ORIGINS=["https://kanymjan.github.io"])
    def test_cors_only_for_monitor_origin(self):
        c = APIClient()
        ok = c.get("/api/v1/health/live", HTTP_ORIGIN="https://kanymjan.github.io")
        self.assertEqual(ok["Access-Control-Allow-Origin"], "https://kanymjan.github.io")
        other = c.get("/api/v1/health/live", HTTP_ORIGIN="https://evil.example")
        self.assertNotIn("Access-Control-Allow-Origin", other)
        devices = c.get("/api/v1/sessions/", HTTP_ORIGIN="https://kanymjan.github.io")
        self.assertNotIn("Access-Control-Allow-Origin", devices)
