import 'dart:io';

/// Canonicalize only the trusted root returned by the platform directory API.
/// Android /data/user/0 and iOS /var may alias their canonical location. Callers
/// must keep checking every private descendant; this does not authorize links in
/// queue, job, receipt, or input paths.
Future<Directory> canonicalApplicationSupportRoot(
  Directory platformRoot,
) async {
  await platformRoot.create(recursive: true);
  return Directory(await platformRoot.resolveSymbolicLinks());
}
