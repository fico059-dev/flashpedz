import 'package:auto_route/annotations.dart';
import 'package:auto_route/auto_route.dart';
import 'package:flashcards/bloc/custom_session/pack_filter/pack_filter_bloc.dart';
import 'package:flashcards/bloc/custom_session/pack_filter/pack_filter_event.dart';
import 'package:flashcards/bloc/custom_session/pack_filter/pack_filter_state.dart';
import 'package:flashcards/domain/enums/pack_selected_filter.dart';
import 'package:flashcards/ui/constants/styles.dart';
import 'package:flashcards/ui/widgets/core/card_factory.dart';
import 'package:flashcards/ui/widgets/core/error_screen.dart';
import 'package:flashcards/ui/widgets/core/loading_overlay_listener.dart';
import 'package:flashcards/utils/firebase_error_mapper.dart';
import 'package:flashcards/domain/models/flashcards/flashcard_filter_counts/pack_filter_counts.dart';
import 'package:flashcards/ui/widgets/core/desktop_layout.dart';
import 'package:flashcards/data/repositories/flashcards/custom_session_repository.dart';
import 'package:flashcards/utils/result.dart';
import 'package:flutter/material.dart';
import 'package:flashcards/bloc/custom_session/studied_filter.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:provider/provider.dart';

@RoutePage()
class FlashcardsFilterPage extends StatefulWidget {
  final List<String> selectedPacks;
  final int allCount;

  const FlashcardsFilterPage({
    super.key,
    required this.selectedPacks,
    required this.allCount,
  });

  @override
  State<FlashcardsFilterPage> createState() => _FlashcardsFilterPageState();
}

class _FlashcardsFilterPageState extends State<FlashcardsFilterPage> {
  void _loadCounts(List<String> packIds, int allCount) {
    context.read<PackFilterBloc>().add(
      PackFilterCountsFetched(packIds: packIds, allCount: allCount),
    );
  }

  @override
  void initState() {
    super.initState();
    _loadCounts(widget.selectedPacks, widget.allCount);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: ReadableWidth(
        maxWidth: 820,
        child: LoadingOverlayListener<PackFilterBloc, PackFilterState>(
          isLoading: (state) => state is PackFilterLoading,
          child: Container(
            padding: EdgeInsets.symmetric(horizontal: horizontalScreenPadding),
            child: BlocBuilder<PackFilterBloc, PackFilterState>(
              builder: (context, state) {
                switch (state) {
                  case PackFilterError(:final error):
                    return ErrorScreen(
                      errorMessage: extractErrorMessage(error),
                      onReload: () =>
                          _loadCounts(widget.selectedPacks, widget.allCount),
                    );
                  case PackFilterLoaded():
                    return _LoadedContent(
                      state: state,
                      packIds: widget.selectedPacks,
                    );
                  default:
                    return SizedBox.expand();
                }
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _LoadedContent extends StatelessWidget {
  final PackFilterLoaded state;
  final List<String> packIds;

  const _LoadedContent({super.key, required this.state, required this.packIds});

  @override
  Widget build(BuildContext context) {
    final selected = state.selectedFilter;
    final bookmarkCount = state.packFilterCounts.bookmarkedCount;
    final seenCount = state.packFilterCounts.seenCount;
    final ignoredCount = state.packFilterCounts.ignoredCount;
    final allCount = state.packFilterCounts.allCount;
    final unseenCount = state.packFilterCounts.unseenCount;

    void selectOption(PackSelectedFilter filter) {
      context.read<PackFilterBloc>().add(PackFilterSelected(filter: filter));
    }

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CardFactory.info(
            title: Text("Select filter"),
            subtitle: Text(
              "Decide which type of cards you want to focus on "
              "within the selected packs.",
            ),
          ),

          SizedBox(height: 40),

          Wrap(
            spacing: 20,
            runSpacing: 10,
            children: [
              ChoiceChip(
                label: Text("All cards $allCount"),
                selected: selected == PackSelectedFilter.all,
                onSelected: (_) => selectOption(PackSelectedFilter.all),
              ),
              ChoiceChip(
                label: Text("Unseen cards $unseenCount"),
                selected: selected == PackSelectedFilter.unseen,
                onSelected: unseenCount > 0
                    ? (_) => selectOption(PackSelectedFilter.unseen)
                    : null,
              ),
              ChoiceChip(
                label: Text("Seen cards ${state.packFilterCounts.seenCount}"),
                selected: selected == PackSelectedFilter.seen,
                onSelected: seenCount > 0
                    ? (_) => selectOption(PackSelectedFilter.seen)
                    : null,
              ),
              ChoiceChip(
                label: Text(
                  "Bookmarked ${state.packFilterCounts.bookmarkedCount}",
                ),
                selected: selected == PackSelectedFilter.bookmarked,
                onSelected: bookmarkCount > 0
                    ? (_) => selectOption(PackSelectedFilter.bookmarked)
                    : null,
              ),
              ChoiceChip(
                label: Text("Ignored ${state.packFilterCounts.ignoredCount}"),
                selected: selected == PackSelectedFilter.ignored,
                onSelected: ignoredCount > 0
                    ? (_) => selectOption(PackSelectedFilter.ignored)
                    : null,
              ),
            ],
          ),

          if (selected == PackSelectedFilter.seen)
            _StudiedChoice(packIds: packIds),

          SizedBox(height: 40),

          Text.rich(
            TextSpan(
              children: [
                TextSpan(text: "• "),
                TextSpan(
                  text: "All Cards",
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                TextSpan(
                  text: " – Includes every card from the selected packs.\n",
                ),

                TextSpan(text: "• "),
                TextSpan(
                  text: "Unseen",
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                TextSpan(
                  text:
                      " – Cards you've never studied, in regular study or "
                      "an exam.\n",
                ),

                TextSpan(text: "• "),
                TextSpan(
                  text: "Seen",
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                TextSpan(text: " – Only cards you've already encountered.\n"),

                TextSpan(text: "• "),
                TextSpan(
                  text: "Bookmarked",
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                TextSpan(text: " – Cards you've marked as important.\n"),

                TextSpan(text: "• "),
                TextSpan(
                  text: "Ignored",
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                TextSpan(text: " – Cards you've previously marked to avoid."),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// For seen cards: all of them, or only those to work on.
class _StudiedChoice extends StatefulWidget {
  final List<String> packIds;

  const _StudiedChoice({required this.packIds});

  @override
  State<_StudiedChoice> createState() => _StudiedChoiceState();
}

class _StudiedChoiceState extends State<_StudiedChoice> {
  /// How many cards each choice gives (null while counting, or if it
  /// couldn't be counted).
  Map<String, int>? _counts;
  var _counting = false;

  @override
  void initState() {
    super.initState();
    _count();
  }

  Future<void> _count() async {
    final repo = context.read<CustomSessionRepository?>();
    if (repo == null) return;
    setState(() => _counting = true);
    final result = await repo.countStudiedChoices(widget.packIds);
    if (!mounted) return;
    setState(() {
      _counting = false;
      if (result case Ok<Map<String, int>>(:final value)) {
        if (value.isNotEmpty) _counts = value;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final notifier = context.watch<StudiedFilterNotifier>();
    final counts = _counts;
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Which studied cards?', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              for (final option in StudiedCardsFilter.values)
                ChoiceChip(
                  label: Text(
                    counts == null
                        ? option.label
                        : '${option.label} (${counts[option.requestValue ?? 'all'] ?? 0})',
                  ),
                  avatar: _counting && counts == null
                      ? const SizedBox.square(
                          dimension: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : null,
                  selected: notifier.value == option,
                  onSelected: (_) => notifier.value = option,
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(notifier.value.description, style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }
}
