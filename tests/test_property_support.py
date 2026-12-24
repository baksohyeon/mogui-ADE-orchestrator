"""Tests for the property_support helpers themselves."""

from __future__ import annotations

from collections.abc import Sequence

import pytest

from property_support import (
    check_property,
    enumerate_sequences,
    seeded_sequences,
    shrink,
)


def _both_b_and_a(steps: Sequence[str]) -> str | None:
    return "BOTH: holds b and a" if "a" in steps and "b" in steps else None


def test_shrink_reduces_to_a_two_step_sequence() -> None:
    minimal, message = shrink(("b", "a", "b", "a"), _both_b_and_a, "BOTH: x")

    assert len(minimal) == 2
    assert set(minimal) == {"a", "b"}
    assert message == "BOTH: holds b and a"


def test_shrink_keeps_the_original_kind_and_does_not_drift() -> None:
    def prop(steps: Sequence[str]) -> str | None:
        if len(steps) == 1:
            return "HARNESS: too short"
        return "REAL: still failing"

    minimal, message = shrink(("x", "y", "z"), prop, "REAL: first")

    assert len(minimal) == 2
    assert message == "REAL: still failing"


def test_check_property_reports_the_failing_case_seed_and_minimal_sequence() -> None:
    cases = [(11, ("a",)), (12, ("b", "a"))]

    with pytest.raises(AssertionError) as caught:
        check_property(_both_b_and_a, cases)

    text = str(caught.value)
    assert "(seed=12)" in text
    assert "minimal=['b', 'a']" in text


def test_raising_property_reports_seed_and_chains_the_exception() -> None:
    def boom(steps: Sequence[str]) -> str | None:
        if "b" in steps:
            raise ValueError("kaput")
        return None

    cases = [(21, ("a",)), (22, ("a", "b", "a"))]

    with pytest.raises(AssertionError) as caught:
        check_property(boom, cases)

    text = str(caught.value)
    assert "(seed=22)" in text
    assert "EXCEPTION[ValueError]: kaput" in text
    assert "minimal=['b']" in text
    assert isinstance(caught.value.__cause__, ValueError)


def test_the_chained_exception_is_the_minimal_one_not_the_first() -> None:
    def prop(steps: Sequence[str]) -> str | None:
        if "b" in steps:
            raise ValueError(f"steps={list(steps)}")
        return None

    with pytest.raises(AssertionError) as caught:
        check_property(prop, [(41, ("a", "b", "a"))])

    assert "minimal=['b']" in str(caught.value)
    assert str(caught.value.__cause__) == "steps=['b']"


def test_a_constant_message_chains_the_last_raised_exception() -> None:
    seen: list[BaseException] = []

    def prop(steps: Sequence[str]) -> str | None:
        if "b" in steps:
            exc = ValueError("same message every time")
            seen.append(exc)
            raise exc
        return None

    with pytest.raises(AssertionError) as caught:
        check_property(prop, [(51, ("a", "b", "a"))])

    assert len(seen) > 1
    assert caught.value.__cause__ is seen[-1]


def test_a_failure_without_a_stored_cause_keeps_the_active_exception_context() -> None:
    outer = RuntimeError("outer")
    try:
        raise outer
    except RuntimeError:
        with pytest.raises(AssertionError) as caught:
            check_property(_both_b_and_a, [(61, ("b", "a"))])

    assert caught.value.__cause__ is None
    assert caught.value.__context__ is outer
    assert caught.value.__suppress_context__ is False


def test_shrinking_does_not_drift_between_exception_types() -> None:
    def prop(steps: Sequence[str]) -> str | None:
        if "a" in steps and "b" in steps:
            raise ValueError("both")
        if "b" in steps:
            raise KeyError("only b")
        return None

    with pytest.raises(AssertionError) as caught:
        check_property(prop, [(31, ("a", "b"))])

    text = str(caught.value)
    assert "(seed=31)" in text
    assert "minimal=['a', 'b']" in text
    assert "EXCEPTION[ValueError]" in text
    assert "KeyError" not in text
    assert isinstance(caught.value.__cause__, ValueError)


def test_seeded_sequences_rejects_a_min_len_below_one() -> None:
    with pytest.raises(ValueError, match="min_len"):
        seeded_sequences("ab", base_seed=1, count=1, min_len=0, max_len=2)


def test_check_property_counts_cases_when_the_property_holds() -> None:
    cases = enumerate(enumerate_sequences("ab", max_len=3))

    assert check_property(lambda _: None, cases) == 2 + 4 + 8
