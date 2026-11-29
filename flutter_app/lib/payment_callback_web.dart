import 'package:web/web.dart' as web;

void cleanCallbackUrl(String url) {
  web.window.history.replaceState(null, '', url);
}
