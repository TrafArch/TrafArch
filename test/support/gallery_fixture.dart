import 'dart:convert';
import 'dart:io';

import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';
import 'package:transit_card_analyzer/gallery/gallery_preferences.dart';

/// Each test may mutate its sample cards or scene data.
GalleryRecord gallerySample() =>
    jsonDecode(File('assets/gallery/fixtures.json').readAsStringSync())
        as GalleryRecord;

GalleryController sampleGalleryController() =>
    GalleryController(GalleryData(gallerySample()));

class EmptyGalleryFaceStore implements GalleryFaceStore {
  @override
  Future<GalleryFaceSnapshot?> read(String cardId) async => null;

  @override
  Future<void> write(String cardId, GalleryFaceSnapshot snapshot) async {}

  @override
  Future<void> delete(String cardId) async {}
}
