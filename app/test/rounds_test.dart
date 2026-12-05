import 'package:collective_mind/rounds.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('countWords', () {
    expect(countWords(''), 0);
    expect(countWords('   '), 0);
    expect(countWords('one  two\nthree'), 3);
  });

  test('nine steps with plan word limits', () {
    expect(rounds.map((r) => r.wordLimit), [250, 200, 200, 100, 100, 100, 100, 100, 150]);
  });
}
