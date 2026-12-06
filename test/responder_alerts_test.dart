import 'package:flutter_test/flutter_test.dart';

import 'package:cdrrmo_app/models.dart';

void main() {
  test('parses the current object shape and its duty status', () {
    final res = ResponderAlerts.fromJson({
      'alerts': [
        {
          'id': 7,
          'reference_no': 'RQ-0007',
          'accident_type': 'motorcycle_collision',
          'status': 'new',
          'latitude': 17.4724,
          'longitude': 121.4676,
        },
      ],
      'duty_status': 'off_duty',
      'on_duty': false,
    });

    expect(res.alerts, hasLength(1));
    expect(res.alerts.first.id, 7);
    expect(res.alerts.first.referenceNo, 'RQ-0007');
    expect(res.dutyStatus, dutyOffDuty);
    expect(res.onDuty, isFalse);
    expect(res.offDuty, isTrue);
  });

  test('parses an off-duty object shape with an empty queue', () {
    final res = ResponderAlerts.fromJson({
      'alerts': <dynamic>[],
      'duty_status': 'available',
      'on_duty': true,
    });

    expect(res.alerts, isEmpty);
    expect(res.dutyStatus, dutyAvailable);
    expect(res.onDuty, isTrue);
    expect(res.offDuty, isFalse);
  });

  test('parses the older bare-list shape without duty information', () {
    final res = ResponderAlerts.fromJson([
      {'id': 1, 'status': 'new'},
      {'id': 2, 'status': 'dispatched'},
    ]);

    expect(res.alerts, hasLength(2));
    expect(res.alerts.map((i) => i.id), [1, 2]);
    expect(res.dutyStatus, isNull);
    expect(res.onDuty, isNull);
    expect(res.offDuty, isFalse);
  });

  test('parses the wrapped data envelope', () {
    final res = ResponderAlerts.fromJson({
      'data': {
        'alerts': [
          {'id': 3, 'status': 'verified'},
        ],
        'duty_status': 'on_mission',
        'on_duty': true,
      },
    });

    expect(res.alerts, hasLength(1));
    expect(res.dutyStatus, dutyOnMission);
    expect(res.onDuty, isTrue);
  });

  test('ignores a malformed alert but keeps the rest of the queue', () {
    final res = ResponderAlerts.fromJson({
      'alerts': [
        'not an incident',
        {'id': 4, 'status': 'new'},
      ],
      'duty_status': 'available',
    });

    expect(res.alerts, hasLength(1));
    expect(res.alerts.first.id, 4);
  });
}
