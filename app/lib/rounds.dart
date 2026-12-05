// Mirrors supabase/functions/_shared/rounds.ts and step_actor() in the migration.
// Index = debates.current_round / turns.round.

/// Who writes a step: both sides at once (blind), or only FOR (a) / AGAINST (b).
enum Actor { both, a, b }

class RoundInfo {
  const RoundInfo(this.label, this.wordLimit, this.who, this.prompt);
  final String label;
  final int wordLimit;
  final Actor who;
  final String prompt;

  bool isMyTurn({required bool iAmA}) => who == Actor.both || who == (iAmA ? Actor.a : Actor.b);
}

const rounds = [
  RoundInfo('Opening', 250, Actor.both, 'Make your case. Your opponent won\'t see it until they\'ve written theirs.'),
  RoundInfo('Rebuttal', 200, Actor.a, 'Take on the strongest points in their opening.'),
  RoundInfo('Rebuttal', 200, Actor.b, 'Take on their opening and the rebuttal they just wrote.'),
  RoundInfo('Question', 100, Actor.a, 'Ask one question that gets at the weak spot in their case.'),
  RoundInfo('Answer', 100, Actor.b, 'Answer their question directly, then add anything that helps your case.'),
  RoundInfo('Question', 100, Actor.b, 'Ask one question that gets at the weak spot in their case.'),
  RoundInfo('Answer', 100, Actor.a, 'Answer their question directly, then add anything that helps your case.'),
  RoundInfo('Fair summary', 100, Actor.both, 'Sum up their position as fairly and strongly as they would. They won\'t see it until they\'ve written theirs.'),
  RoundInfo('Closing', 150, Actor.both, 'Make your final case. Your opponent won\'t see it until they\'ve written theirs.'),
];

int countWords(String text) {
  final t = text.trim();
  return t.isEmpty ? 0 : t.split(RegExp(r'\s+')).length;
}
