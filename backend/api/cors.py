from django.conf import settings

# Только чтение для страницы мониторинга: проверки здоровья и список серверов.
_PREFIXES = ("/api/v1/health/", "/api/v1/servers/")


class MonitorCorsMiddleware:
    """Разрешает GET с разрешённых адресов (страница мониторинга) и больше ничего."""

    def __init__(self, get_response):
        self.get_response = get_response

    def __call__(self, request):
        response = self.get_response(request)
        origin = request.headers.get("Origin")
        if (
            origin
            and request.method in ("GET", "HEAD")
            and request.path.startswith(_PREFIXES)
            and origin in getattr(settings, "CORS_MONITOR_ORIGINS", [])
        ):
            response["Access-Control-Allow-Origin"] = origin
            response["Vary"] = "Origin"
        return response
