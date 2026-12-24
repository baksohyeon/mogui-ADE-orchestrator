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


def test_check_property_reports_seed_and_minimal_sequence() -> None:
    cases = seeded_sequences("ab", base_seed=7, count=50, min_len=4, max_len=6)

    with pytest.raises(AssertionError) as caught:
        check_property(_both_b_and_a, cases)

    text = str(caught.value)
    assert "(seed=" in text
    assert "minimal=" in text
    seed = int(text.split("seed=")[1].split(")")[0])
    assert 7 <= seed < 57


def test_raising_property_reports_seed_and_chains_the_exception() -> None:
    def boom(steps: Sequence[str]) -> str | None:
        if "b" in steps:
            raise ValueError("kaput")
        return None

    cases = seeded_sequences("ab", base_seed=100, count=50, min_len=3, max_len=5)

    with pytest.raises(AssertionError) as caught:
        check_property(boom, cases)

    text = str(caught.value)
    assert "(seed=" in text
    assert "EXCEPTION: ValueError: kaput" in text
    assert "minimal=['b']" in text
    assert isinstance(caught.value.__cause__, ValueError)


def test_check_property_counts_cases_when_the_property_holds() -> None:
    cases = enumerate(enumerate_sequences("ab", max_len=3))

    assert check_property(lambda _: None, cases) == 2 + 4 + 8
