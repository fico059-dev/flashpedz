import 'package:equatable/equatable.dart';
import 'package:flashcards/data/services/api/dto/flashcards/tag/tag_dto.dart';

class Tag extends Equatable {
  final String id;
  final String name;

  const Tag({required this.id, required this.name});

  factory Tag.fromName(String tagName) {
    final normalizedId = _normalizeTag(tagName);
    final displayName = _displayName(tagName);
    return Tag(id: normalizedId, name: displayName);
  }

  factory Tag.fromId(String id) {
    final displayName = _displayName(id);
    return Tag(id: id, name: displayName);
  }

  /// Normalize a tag for internal ID: lowercased, spaces to '__', dashes preserved.
  static String _normalizeTag(String tag) {
    return safeTagText(tag)
        .trim()
        .toLowerCase()
        .replaceAll(
          RegExp(r'\s+'),
          '__',
        ) // Replace spaces with double underscore
        .replaceAll(
          RegExp(r'^_+|_+$'),
          '',
        ); // Trim leading/trailing underscores
  }

  /// Display formatter: restores spacing, capitalizes words. Topics read
  /// "Topic: Cardiology".
  static String _displayName(String tag) {
    if (tag.toLowerCase().startsWith(topicTagPrefix)) {
      return 'Topic: ${_displayName(tag.substring(topicTagPrefix.length))}';
    }
    if (tag.toLowerCase().startsWith(referenceTagPrefix)) {
      // Spelled as typed (AAP, NeoReviews).
      return 'Ref: ${safeTagText(tag.substring(referenceTagPrefix.length)).replaceAll('__', ' ')}';
    }
    return safeTagText(tag)
        .replaceAll('__', ' ') // Convert internal separator to space
        .split(' ')
        .map(
          (word) => word.isEmpty
              ? ''
              : '${word[0].toUpperCase()}${word.substring(1)}',
        )
        .join(' ')
        // "Genetic/Metabolic": each part capitalised.
        .replaceAllMapped(
          RegExp('\u2215(\\S)'),
          (m) => '\u2215${m[1]!.toUpperCase()}',
        );
  }

  /// The card's topic (e.g. Cardiology), kept as a tag with a prefix so
  /// packs count and filter topics like tags.
  bool get isTopic => id.startsWith(topicTagPrefix);

  /// The topic's name without "Topic: ".
  String get topicName =>
      isTopic ? Tag.fromId(id.substring(topicTagPrefix.length)).name : name;

  /// The tag holding the topic [name].
  factory Tag.topic(String name) =>
      Tag.fromName('$topicTagPrefix${name.trim()}');

  /// A source the card comes from (e.g. Nelson 22e, AAP 2024), kept as a
  /// tag with a prefix like topics. A card can have several.
  bool get isReference => id.startsWith(referenceTagPrefix);

  /// The reference's name without "Ref: ".
  String get referenceName => isReference
      ? id.substring(referenceTagPrefix.length).replaceAll('__', ' ')
      : name;

  /// The tag holding the reference [name], spelled as typed.
  factory Tag.reference(String name) {
    final words = safeTagText(name.trim()).split(RegExp(r'\s+')).join(' ');
    return Tag(
      id: '$referenceTagPrefix${words.replaceAll(' ', '__')}',
      name: 'Ref: $words',
    );
  }

  /// The reference among [existing] with this name whatever its case
  /// (so "aap 2024" reuses "AAP 2024"), or a new one.
  static Tag referenceIn(Iterable<Tag> existing, String name) {
    final wanted = Tag.reference(name);
    for (final tag in existing) {
      if (tag.isReference && tag.id.toLowerCase() == wanted.id.toLowerCase()) {
        return tag;
      }
    }
    return wanted;
  }

  /// An ordinary tag (not a topic or a reference).
  bool get isPlain => !isTopic && !isReference;

  @override
  List<Object?> get props => [id, name];
}

/// Tag ids starting with this are topics.
/// A tag is saved under its id, and a "/" there would be read as a folder:
/// it is kept as the look-alike "∕" (so "Genetic/Metabolic" reads the
/// same).
String safeTagText(String text) => text.replaceAll('/', '\u2215');

const topicTagPrefix = 'topic--';
const referenceTagPrefix = 'ref--';

Map<String, int> updatePackTagCounts(
  Map<String, int> packTagsMap,
  List<String> oldTags,
  List<String> newTags,
) {
  final oldSet = Set<String>.from(oldTags);
  final newSet = Set<String>.from(newTags);
  final packTags = Map<String, int>.from(packTagsMap);

  // Tags to add: in new but not in old
  for (final tag in newSet) {
    if (!oldSet.contains(tag)) {
      packTags[tag] = (packTags[tag] ?? 0) + 1;
    }
  }

  // Tags to remove: in old but not in new
  for (final tag in oldSet) {
    if (!newSet.contains(tag)) {
      if (!packTags.containsKey(tag)) {
        throw Exception('Tag "$tag" not found in packTags');
      }
      if (packTags[tag] == 1) {
        packTags.remove(tag);
      } else {
        packTags[tag] = packTags[tag]! - 1;
      }
    }
  }

  return packTags;
}

Map<String, int> addTagsToPackMap(
  Map<String, int> packTags,
  List<String> newTags,
) {
  final newMap = Map<String, int>.of(packTags);
  for (final tag in newTags) {
    var tagCount = newMap[tag];
    if (tagCount == null) {
      newMap[tag] = 1;
      continue;
    }

    newMap[tag] = tagCount + 1;
  }
  return newMap;
}

Map<String, int> removeTagsFromPackMap(
  Map<String, int> packTags,
  List<String> tagsToRemove,
) {
  final newMap = Map<String, int>.of(packTags);

  for (final tag in tagsToRemove) {
    var tagCount = newMap[tag];
    if (tagCount == null) {
      throw Exception(
        "Pack tags and flashcard tags out of sync, you are trying to "
        "remove tag from flashcard that is not inside a pack",
      );
    }

    --tagCount;
    if (tagCount == 0) {
      newMap.remove(tag);
      continue;
    }
    newMap[tag] = tagCount;
  }

  return newMap;
}

extension TagListX on List<Tag> {
  List<String> toIdList() => map((tag) => tag.id).toList();

  List<TagDto> findNewTagsDto(List<Tag> allAvailableTags) => where(
    (tag) => !allAvailableTags.contains(tag),
  ).map(TagDto.fromTagDomain).toList();

  List<Tag> findNewTags(List<Tag> allAvailableTags) =>
      where((tag) => !allAvailableTags.contains(tag)).toList();
}

extension StringListX on List<String> {
  List<Tag> toTagList() => map((el) => Tag.fromId(el)).toList();
}
