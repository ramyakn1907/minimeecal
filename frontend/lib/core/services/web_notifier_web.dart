import 'dart:js_interop';
import 'package:web/web.dart' as web;

bool get isWebNotificationGranted {
  try {
    return web.Notification.permission == 'granted';
  } catch (_) {
    return false;
  }
}

Future<bool> requestWebNotificationPermission() async {
  try {
    final result = await web.Notification.requestPermission().toDart;
    return result.toDart == 'granted';
  } catch (_) {
    return false;
  }
}

void showWebNotification(String title, String body) {
  try {
    if (web.Notification.permission != 'granted') return;
    web.Notification(
      title,
      web.NotificationOptions(body: body),
    );
  } catch (_) {}
}
