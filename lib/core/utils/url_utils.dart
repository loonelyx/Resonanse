String trackLabelFromUrl(String trackUrl) {
  final Uri uri = Uri.parse(trackUrl);
  if (uri.pathSegments.isEmpty) {
    return 'Ничего не играет';
  }
  final String segment = uri.pathSegments.last.trim();
  if (segment.isEmpty) {
    return 'Ничего не играет';
  }
  return Uri.decodeComponent(segment);
}
