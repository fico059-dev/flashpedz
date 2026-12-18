import 'package:flashcards/data/services/ai/study_assistant_api.dart';
import 'package:flashcards/ui/pages/ai/study_assistant_page.dart';
import 'package:flashcards/ui/pages/profile/admin_dashboard/assistant_admin_page.dart';
import 'package:flashcards/ui/widgets/flashcard/flashcard_test/flashcard_top_row/widgets/popup_menu_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeApi extends StudyAssistantApi {
  final List<List<AssistantMessage>> asked = [];
  final List<String?> cardIds = [];
  final List<ExamProposal> saved = [];
  Object? failWith;
  AssistantAnswer answer = const AssistantAnswer(
    reply: 'Here is your exam: **12 cards** on thyroid.\n- Hypothyroidism',
    proposal: ExamProposal(
      name: 'Thyroid disorders',
      cardIds: ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i', 'j', 'k', 'l'],
    ),
    used: 3,
    limit: 20,
  );

  @override
  Future<AssistantAnswer> ask(
    List<AssistantMessage> messages, {
    String? cardId,
  }) async {
    asked.add(messages);
    cardIds.add(cardId);
    final error = failWith;
    if (error != null) {
      failWith = null;
      throw error;
    }
    return answer;
  }

  @override
  Future<SavedExam> createExam(ExamProposal proposal) async {
    saved.add(proposal);
    return SavedExam(
      sessionId: 's1',
      name: proposal.name,
      cardCount: proposal.cardIds.length,
      isPaid: false,
    );
  }
}

Widget _app(Widget home) => MaterialApp(
  home: Builder(
    builder: (context) => Scaffold(
      body: Center(
        child: TextButton(
          onPressed: () => Navigator.of(
            context,
          ).push(MaterialPageRoute(builder: (_) => home)),
          child: const Text('open'),
        ),
      ),
    ),
  ),
);

void main() {
  test('assistant text: bold and bullets', () {
    final span = assistantText('A **b** c\n- one\n* two\nx ** y', null);
    final parts = span.children!.cast<TextSpan>();
    expect(span.toPlainText(), 'A b c\n•  one\n•  two\nx ** y');
    expect(
      parts.firstWhere((s) => s.text == 'b').style?.fontWeight,
      FontWeight.bold,
    );
  });

  testWidgets('asks for an exam, shows it, and starts it', (tester) async {
    final api = _FakeApi();
    SavedExam? opened;
    await tester.pumpWidget(
      _app(StudyAssistantPage(api: api, onExamSaved: (exam) => opened = exam)),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Make an exam on thyroid disorders'));
    await tester.pumpAndSettle();

    expect(api.asked.single.single.text, 'Make an exam on thyroid disorders');
    expect(api.cardIds.single, isNull);
    expect(find.text('Thyroid disorders'), findsOneWidget);
    expect(find.text('12 cards'), findsOneWidget);
    expect(find.text('3 of 20 questions used today'), findsOneWidget);

    // A follow-up sends the whole chat.
    await tester.enterText(find.byType(TextField), 'Only the hard ones');
    await tester.tap(find.byTooltip('Send'));
    await tester.pumpAndSettle();
    expect(api.asked.last.map((m) => m.fromUser).toList(), [true, false, true]);

    await tester.tap(find.text('Start').first);
    await tester.pumpAndSettle();
    expect(api.saved.single.name, 'Thyroid disorders');
    expect(opened?.sessionId, 's1');
    expect(find.byType(StudyAssistantPage), findsNothing);
  });

  testWidgets('explains a card at once, and retries after an error', (
    tester,
  ) async {
    final api = _FakeApi()
      ..failWith = Exception('offline')
      ..answer = const AssistantAnswer(
        reply: 'Because TSH rises first.',
        used: 1,
        limit: 20,
      );
    await tester.pumpWidget(
      _app(
        StudyAssistantPage(
          api: api,
          cardId: 'card7',
          initialQuestion: 'Explain this card',
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(api.cardIds.single, 'card7');
    expect(find.text('Retry'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.textContaining('TSH rises first'), findsOneWidget);
    expect(api.asked.last.single.text, 'Explain this card');
    expect(find.text('Start'), findsNothing);
  });

  testWidgets('the card menu has "Explain with AI" only when allowed', (
    tester,
  ) async {
    var explained = false;
    Future<void> openMenu({VoidCallback? onExplain}) async {
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          home: Scaffold(
            body: PopupMenuButtonTopRow(
              onReport: () {},
              enabled: true,
              onExplain: onExplain,
            ),
          ),
        ),
      );
      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pumpAndSettle();
    }

    await openMenu();
    expect(find.text('Explain with AI'), findsNothing);

    await openMenu(onExplain: () => explained = true);
    await tester.tap(find.text('Explain with AI'));
    await tester.pumpAndSettle();
    expect(explained, isTrue);
  });

  testWidgets('admins open the assistant to everyone or close it', (
    tester,
  ) async {
    var saved = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        home: AssistantAdminPage(
          read: () async => true,
          save: (everyone) async => saved.add(everyone),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Every signed-in user can ask the AI.'), findsOneWidget);

    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(saved, [false]);
    expect(find.text('Only admins can ask the AI.'), findsOneWidget);
    expect(StudyAssistantAccess.forEveryone.value, isFalse);

    // Signed-in users see the assistant once it's open to everyone.
    StudyAssistantAccess.forEveryone.value = true;
    late bool allowed;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            allowed = canUseStudyAssistant(context);
            return const SizedBox();
          },
        ),
      ),
    );
    expect(allowed, isTrue);
    StudyAssistantAccess.forEveryone.value = false;
  });
}
