import 'package:cloud_functions/cloud_functions.dart';

/// One message in the AI assistant chat.
class AssistantMessage {
  final bool fromUser;
  final String text;

  /// An exam the assistant prepared (assistant messages only).
  final ExamProposal? proposal;

  const AssistantMessage({
    required this.fromUser,
    required this.text,
    this.proposal,
  });

  Map<String, String> toJson() => {
    'role': fromUser ? 'user' : 'assistant',
    'text': text,
  };
}

/// Cards the assistant picked for an exam, saved only when the student
/// taps Start.
class ExamProposal {
  final String name;
  final List<String> cardIds;

  const ExamProposal({required this.name, required this.cardIds});

  static ExamProposal? fromJson(Object? json) {
    if (json is! Map) return null;
    final ids = (json['cardIds'] as List?)?.whereType<String>().toList();
    if (ids == null || ids.isEmpty) return null;
    return ExamProposal(name: '${json['name'] ?? 'AI exam'}', cardIds: ids);
  }
}

/// The assistant's answer to a question.
class AssistantAnswer {
  final String reply;
  final ExamProposal? proposal;

  /// Questions used today and the daily limit.
  final int used;
  final int limit;

  const AssistantAnswer({
    required this.reply,
    this.proposal,
    required this.used,
    required this.limit,
  });
}

/// An exam saved from a proposal.
class SavedExam {
  final String sessionId;
  final String name;
  final int cardCount;
  final bool isPaid;

  const SavedExam({
    required this.sessionId,
    required this.name,
    required this.cardCount,
    required this.isPaid,
  });
}

/// Talks to the AI study assistant (Cloud Functions askStudyAssistant and
/// createAssistantExam).
class StudyAssistantApi {
  const StudyAssistantApi();

  /// Asks about the chat so far (ending with the question). With [cardId],
  /// the assistant also gets that card (to explain it).
  Future<AssistantAnswer> ask(
    List<AssistantMessage> messages, {
    String? cardId,
  }) async {
    final result = await FirebaseFunctions.instance
        .httpsCallable(
          'askStudyAssistant',
          // Building an exam can take the assistant a minute or two.
          options: HttpsCallableOptions(timeout: const Duration(minutes: 9)),
        )
        .call({
          'messages': messages.map((m) => m.toJson()).toList(),
          'cardId': ?cardId,
        });
    final data = Map<String, dynamic>.from(result.data as Map);
    return AssistantAnswer(
      reply: '${data['reply'] ?? ''}',
      proposal: ExamProposal.fromJson(data['proposal']),
      used: (data['used'] as num?)?.toInt() ?? 0,
      limit: (data['limit'] as num?)?.toInt() ?? 0,
    );
  }

  /// Saves the proposed exam.
  Future<SavedExam> createExam(ExamProposal proposal) async {
    final result = await FirebaseFunctions.instance
        .httpsCallable('createAssistantExam')
        .call({'name': proposal.name, 'cardIds': proposal.cardIds});
    final data = Map<String, dynamic>.from(result.data as Map);
    return SavedExam(
      sessionId: '${data['sessionId']}',
      name: '${data['name'] ?? proposal.name}',
      cardCount: (data['cardCount'] as num?)?.toInt() ?? 0,
      isPaid: data['isPaid'] == true,
    );
  }
}
