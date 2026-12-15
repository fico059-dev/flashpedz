import 'package:flashcards/domain/models/flashcards/tag/tag.dart';
import 'package:flashcards/ui/theme/themes.dart';
import 'package:flashcards/ui/widgets/profile/admin_dashboard/flashcard_builder/tag_input.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('the card editor: references are added and shown apart', (
    tester,
  ) async {
    final selected = <Tag>[Tag.fromName('dara'), Tag.topic('Renal')];
    await tester.pumpWidget(
      MaterialApp(
        theme: lightThemeData,
        home: Scaffold(
          body: SingleChildScrollView(
            child: StatefulBuilder(
              builder: (context, setState) => TagInput(
                suggestedTags: [Tag.reference('AAP 2024')],
                selectedTags: selected,
                onTagAdded: (tag) => setState(() => selected.add(tag)),
                onTagRemoved: (tag) => setState(() => selected.remove(tag)),
              ),
            ),
          ),
        ),
      ),
    );
    final field = find.widgetWithText(TextField, 'References (optional)');
    await tester.enterText(field, 'Nelson 22e');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(selected, contains(Tag.reference('Nelson 22e')));
    expect(find.text('Ref: Nelson 22e'), findsOneWidget);
    // Topic and plain tags are unchanged.
    expect(selected, containsAll([Tag.fromName('dara'), Tag.topic('Renal')]));

    // An existing reference is suggested.
    await tester.enterText(field, 'aap');
    await tester.pumpAndSettle();
    await tester.tap(find.text('AAP 2024'));
    await tester.pumpAndSettle();
    expect(selected, contains(Tag.reference('AAP 2024')));
  });
}
