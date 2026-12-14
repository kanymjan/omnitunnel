import 'package:flutter_test/flutter_test.dart';
import 'package:omnitunnel/data/api/models.dart';
import 'package:omnitunnel/features/managed/server_picker.dart';

/// Замер с заданным временем ответа; null — сервер не ответил.
class _Probe implements ServerProbe {
  _Probe(this.ms);
  final Map<String, int?> ms;
  @override
  bool canMeasure(NodeInfo node) => true;
  @override
  Future<Duration?> measure(NodeInfo node) async {
    final v = ms[node.id];
    return v == null ? null : Duration(milliseconds: v);
  }
}

const a = NodeInfo(id: 'a', label: 'A', alive: true, load: 0.3);
const b = NodeInfo(id: 'b', label: 'B', alive: true, load: 0.3);
const c = NodeInfo(id: 'c', label: 'C', alive: true, load: 0.3);

void main() {
  test('выбирает самый быстрый сервер', () async {
    final p = ServerPicker(probe: _Probe({'a': 120, 'b': 40, 'c': 200}));
    final r = (await p.evaluate([a, b, c]))!;
    expect(r.best.id, 'b');
    expect(r.ranked.map((n) => n.id), ['b', 'a', 'c']);
    expect(r.reason, PickReason.fastest);
  });

  test('загрузка сервера тоже важна', () async {
    const busy = NodeInfo(id: 'busy', label: 'B', alive: true, load: 0.95);
    const free = NodeInfo(id: 'free', label: 'F', alive: true, load: 0.05);
    final p = ServerPicker(probe: _Probe({'busy': 50, 'free': 70}));
    final r = (await p.evaluate([busy, free]))!;
    expect(r.best.id, 'free');
    expect(r.reason, PickReason.leastLoaded);
  });

  test('мёртвые серверы не выбираются', () async {
    const dead = NodeInfo(id: 'dead', label: 'D', alive: false);
    final p = ServerPicker(probe: _Probe({'dead': 1, 'a': 100}));
    final r = (await p.evaluate([dead, a]))!;
    expect(r.best.id, 'a');
    expect(r.reason, PickReason.onlyOne);
    expect(await p.evaluate([dead]), isNull);
  });

  test('один случайный быстрый замер не сразу меняет оценку (обучение)', () async {
    final probe = _Probe({'a': 100, 'b': 110});
    final p = ServerPicker(probe: probe);
    for (var i = 0; i < 5; i++) {
      await p.evaluate([a, b]);
    }
    probe.ms['b'] = 10; // один всплеск
    final r = (await p.evaluate([a, b]))!;
    expect(p.statsFor('b').latencyMs, greaterThan(50));
    expect(r.best.id, 'b'); // уже лучше, но…
    expect(p.shouldSwitch('a', r), isFalse); // …одного раза мало
  });

  test('переключается, только если сервер лучше на 20% две проверки подряд', () async {
    final probe = _Probe({'a': 100, 'b': 100});
    final p = ServerPicker(probe: probe, smoothing: 1); // без сглаживания для ясности
    var r = (await p.evaluate([a, b]))!;
    expect(p.shouldSwitch('a', r), isFalse);

    probe.ms['b'] = 90; // лучше всего на 10% — мало
    r = (await p.evaluate([a, b]))!;
    expect(p.shouldSwitch('a', r), isFalse);
    r = (await p.evaluate([a, b]))!;
    expect(p.shouldSwitch('a', r), isFalse);

    probe.ms['b'] = 50; // лучше на 50%
    r = (await p.evaluate([a, b]))!;
    expect(p.shouldSwitch('a', r), isFalse, reason: 'первая проверка');
    r = (await p.evaluate([a, b]))!;
    expect(p.shouldSwitch('a', r), isTrue, reason: 'вторая подряд');
  });

  test('если текущий сервер пропал — уходим сразу', () async {
    final p = ServerPicker(probe: _Probe({'a': 100, 'b': 100}));
    const aDead = NodeInfo(id: 'a', label: 'A', alive: false);
    final r = (await p.evaluate([aDead, b]))!;
    expect(p.shouldSwitch('a', r), isTrue);
  });

  test('сбои опускают сервер вниз, а потом забываются', () async {
    final probe = _Probe({'a': 60, 'b': 100});
    final p = ServerPicker(probe: probe);
    p.recordFailure('a');
    p.recordFailure('a');
    var r = (await p.evaluate([a, b]))!;
    expect(r.best.id, 'b');
    for (var i = 0; i < 10; i++) {
      r = (await p.evaluate([a, b]))!;
    }
    expect(r.best.id, 'a');
  });

  test('не ответил на замер — это сбой', () async {
    final p = ServerPicker(probe: _Probe({'a': null, 'b': 300}));
    final r = (await p.evaluate([a, b]))!;
    expect(r.best.id, 'b');
    expect(p.statsFor('a').failPenalty, greaterThan(0));
  });
}
