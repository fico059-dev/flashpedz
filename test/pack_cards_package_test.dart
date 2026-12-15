import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flashcards/data/services/api/dto/flashcards/flashcard/flashcard_dto.dart';
import 'package:flashcards/data/services/api/flashcards/flashcard_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the server\'s compressed pack package is read back', () {
    final json = jsonEncode([
      {
        'id': 'a',
        'packId': 'nicu',
        'question': 'Apnea of prematurity',
        'answer': 'Caffeine',
        'isPaid': true,
        'tags': ['topic--neuro', 'ref--Nelson__22e'],
        'answerImageUrl': 'https://img/a.png',
        'sourceKey': 'anki:x',
      },
    ]);
    final gzip = base64Encode(GZipEncoder().encodeBytes(utf8.encode(json)));
    final card = decodePackCards(gzip).single.toDomain();
    expect(card.id, 'a');
    expect(card.question, 'Apnea of prematurity');
    expect(card.isPaid, isTrue);
    expect(card.tags.map((t) => t.id), ['topic--neuro', 'ref--Nelson__22e']);
    expect(card.answerImageUrl, 'https://img/a.png');
    expect(card.sourceKey, 'anki:x');
  });
}
