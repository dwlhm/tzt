package pattern_tests

import "core:testing"
import "tzt:pattern"

@(test)
what_a_typed_pattern_means :: proc(t: ^testing.T) {
	cases := []struct {
		typed:      string,
		plain:      bool,
		expression: bool,
		any_case:   bool,
	} {
		{"word", false, false, true},
		{"Word", false, false, false},
		{"w.rd", false, true, true},
		{"W.rd", false, true, false},
		{"\\Sx", false, true, true}, // the letter of an escape is no capital
		{"\\Sx", true, false, false}, // as plain text it is
		{"w.rd", true, false, true},
		{"[foo", false, false, true}, // no valid expression: finds itself
		{"", false, false, true},
	}
	for c in cases {
		expression, any_case := pattern.read(c.typed, c.plain)
		compiled, is_expression := expression.?
		if is_expression do pattern.free_expression(compiled)
		testing.expect_value(t, is_expression, c.expression)
		testing.expect_value(t, any_case, c.any_case)
	}
}

@(test)
contains_with_and_without_case :: proc(t: ^testing.T) {
	testing.expect(t, pattern.contains("a Word", "word", true))
	testing.expect(t, !pattern.contains("a Word", "word", false))
	testing.expect(t, pattern.contains("a Word", "Word", false))
	testing.expect(t, pattern.contains("wwword", "word", true))
	testing.expect(t, !pattern.contains("wor", "word", true))
	testing.expect(t, pattern.contains("", "", true))
	testing.expect(t, pattern.contains("É\xff", "\xff", true))
}
