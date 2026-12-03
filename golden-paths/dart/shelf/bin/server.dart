// Golden path — server-side Dart / shelf (B268): the service on $PORT (default 8080); SIGTERM drains and stops.
import 'dart:io';

import 'package:golden_dart_shelf/golden.dart';

Future<void> main() => serve(Platform.environment);
