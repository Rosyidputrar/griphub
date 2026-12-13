/// The last segment of a `/` path, ignoring a trailing slash.
String baseName(String path) {
  final trimmed = path.length > 1 && path.endsWith('/') ? path.substring(0, path.length - 1) : path;
  return trimmed.substring(trimmed.lastIndexOf('/') + 1);
}

/// [name] under [dir], with exactly one `/` between them.
String joinPath(String dir, String name) => dir.endsWith('/') ? '$dir$name' : '$dir/$name';
