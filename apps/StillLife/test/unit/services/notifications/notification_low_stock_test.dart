import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:still_life/services/notifications/notification_service.dart';

class _MockPlugin extends Mock implements FlutterLocalNotificationsPlugin {}

class _FakeNotificationDetails extends Fake implements NotificationDetails {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    registerFallbackValue(_FakeNotificationDetails());
  });

  test('showLowStockAlert calls plugin.show with low-stock message', () async {
    final plugin = _MockPlugin();
    when(
      () => plugin.show(
        id: any(named: 'id'),
        title: any(named: 'title'),
        body: any(named: 'body'),
        notificationDetails: any(named: 'notificationDetails'),
      ),
    ).thenAnswer((_) async {});
    final svc = NotificationService(plugin: plugin);

    await svc.showLowStockAlert(
      itemId: 'item-1',
      itemName: 'Coffee',
      quantity: 2.0,
      threshold: 3.0,
    );

    verify(
      () => plugin.show(
        id: any(named: 'id'),
        title: 'Low Stock: Coffee',
        body: '2.0 remaining (threshold: 3.0)',
        notificationDetails: any(named: 'notificationDetails'),
      ),
    ).called(1);
  });
}
