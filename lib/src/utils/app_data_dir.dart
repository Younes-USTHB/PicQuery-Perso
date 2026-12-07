import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Folder holding the index, settings and logs.
///
/// On a phone this stays the app's private documents folder (unchanged, so
/// existing indexes are kept). On a computer the documents folder is the
/// user's shared Documents folder, where the official PicQuery keeps its
/// files too; this version uses its own application-support folder instead
/// (%APPDATA%\Grey\PicQuery Perso on Windows), so both apps never share or
/// overwrite each other's index.
Future<Directory> appDataDirectory() async {
  if (Platform.isAndroid || Platform.isIOS) {
    return getApplicationDocumentsDirectory();
  }
  final dir = await getApplicationSupportDirectory();
  await dir.create(recursive: true);
  return dir;
}
