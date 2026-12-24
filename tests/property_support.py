"""Stdlib helpers for small property tests: seeded generation, enumeration, shrinking.

A property is a function from a sequence of steps to ``None`` (holds) or a
string describing the violation. ``check_property`` runs it over candidate
sequences and, on the first failure, shrinks the sequence and raises an
``AssertionError`` that names the seed and the minimal sequence.
"""

from __future__ import annotations

import itertools
import random
from collections.abc import Callable, Iterable, Iterator, Sequence
from typing import TypeVar

Step = TypeVar("Step")
Property = Callable[[Sequence[Step]], "str | None"]


def seeded_sequences(
    domain: Sequence[Step],
    *,
    base_seed: int,
    count: int,
    min_len: int,
    max_len: int,
) -> Iterator[tuple[int, tuple[Step, ...]]]:
    """Yield ``(seed, sequence)``; the case seed alone regenerates its sequence."""

    for index in range(count):
        seed = base_seed + index
        rng = random.Random(seed)
        length = rng.randint(min_len, max_len)
        yield seed, tuple(rng.choice(domain) for _ in range(length))


def enumerate_sequences(
    domain: Sequence[Step], *, max_len: int
) -> Iterator[tuple[Step, ...]]:
    """Yield every sequence over ``domain`` of length 1 through ``max_len``."""

    for length in range(1, max_len + 1):
        yield from itertools.product(domain, repeat=length)


def shrink(
    steps: Sequence[Step], still_fails: Callable[[Sequence[Step]], bool]
) -> tuple[Step, ...]:
    """Drop one step at a time while the property still fails, until none can go."""

    current = tuple(steps)
    shrunk = True
    while shrunk:
        shrunk = False
        for index in range(len(current)):
            candidate = current[:index] + current[index + 1 :]
            if candidate and still_fails(candidate):
                current = candidate
                shrunk = True
                break
    return current


def check_property(
    prop: Property,
    cases: Iterable[tuple[object, Sequence[Step]]],
) -> int:
    """Run ``prop`` over ``(label, sequence)`` cases; return how many ran.

    ``label`` is the seed for generated cases or a short tag for enumerated ones.
    """

    ran = 0
    for label, steps in cases:
        ran += 1
        message = prop(steps)
        if message is None:
            continue
        minimal = shrink(steps, lambda candidate: prop(candidate) is not None)
        raise AssertionError(
            f"property failed (seed={label}): {message}; "
            f"original={list(steps)}; minimal={list(minimal)}; "
            f"minimal failure: {prop(minimal)}"
        )
    return ran
