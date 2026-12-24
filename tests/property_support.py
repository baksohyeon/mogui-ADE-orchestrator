"""Stdlib helpers for small property tests: seeded generation, enumeration, shrinking.

A property is a function from a non-empty sequence of steps to ``None`` (holds)
or a violation string shaped ``KIND: detail``. ``check_property`` runs it over
candidate sequences and, on the first failure, shrinks the sequence while the
same kind of violation persists, then raises an ``AssertionError`` that names
the seed and the minimal sequence. A property that raises is reported as an
``EXCEPTION`` violation, with the original exception chained.
"""

from __future__ import annotations

import itertools
import random
from collections.abc import Callable, Iterable, Iterator, Sequence
from typing import TypeVar

Step = TypeVar("Step")
Property = Callable[[Sequence[Step]], "str | None"]

EXCEPTION_KIND = "EXCEPTION"


def violation_kind(message: str) -> str:
    """Return the ``KIND`` of a ``KIND: detail`` violation string."""

    return message.split(":", 1)[0]


def seeded_sequences(
    domain: Sequence[Step],
    *,
    base_seed: int,
    count: int,
    min_len: int,
    max_len: int,
) -> Iterator[tuple[int, tuple[Step, ...]]]:
    """Yield ``(seed, sequence)``; the case seed alone regenerates its sequence.

    Raises ``ValueError`` when ``min_len < 1``: a property is only defined on
    non-empty sequences.
    """

    if min_len < 1:
        raise ValueError(f"min_len must be at least 1, got {min_len}")

    def generate() -> Iterator[tuple[int, tuple[Step, ...]]]:
        for index in range(count):
            seed = base_seed + index
            rng = random.Random(seed)
            length = rng.randint(min_len, max_len)
            yield seed, tuple(rng.choice(domain) for _ in range(length))

    return generate()


def enumerate_sequences(
    domain: Sequence[Step], *, max_len: int
) -> Iterator[tuple[Step, ...]]:
    """Yield every sequence over ``domain`` of length 1 through ``max_len``."""

    for length in range(1, max_len + 1):
        yield from itertools.product(domain, repeat=length)


def shrink(
    steps: Sequence[Step], prop: Property, message: str
) -> tuple[tuple[Step, ...], str]:
    """Drop one step at a time while ``prop`` still fails with the same kind.

    Sequences stay non-empty. Returns the minimal sequence and its violation,
    taken from the last failing candidate so the property is not run again.
    """

    kind = violation_kind(message)
    current = tuple(steps)
    shrunk = True
    while shrunk:
        shrunk = False
        for index in range(len(current)):
            candidate = current[:index] + current[index + 1 :]
            if not candidate:
                continue
            found = prop(candidate)
            if found is not None and violation_kind(found) == kind:
                current, message = candidate, found
                shrunk = True
                break
    return current, message


def guarded(prop: Property) -> tuple[Property, list[BaseException]]:
    """Wrap ``prop`` so an exception becomes an ``EXCEPTION[Type]`` violation.

    The exception type is part of the kind, so shrinking cannot drift from one
    exception type to another.

    The second value collects the exceptions raised so far; the one matching
    the minimal failure is chained onto the final failure to keep its traceback.
    """

    raised: list[BaseException] = []

    def wrapper(steps: Sequence[Step]) -> str | None:
        try:
            return prop(steps)
        except Exception as exc:  # noqa: BLE001 - any property error is a violation
            raised.append(exc)
            return f"{EXCEPTION_KIND}[{type(exc).__name__}]: {exc}"

    return wrapper, raised


def check_property(
    prop: Property,
    cases: Iterable[tuple[object, Sequence[Step]]],
) -> int:
    """Run ``prop`` over ``(label, sequence)`` cases; return how many ran.

    ``label`` is the seed for generated cases or a short tag for enumerated ones.
    """

    safe, raised = guarded(prop)
    ran = 0
    for label, steps in cases:
        ran += 1
        message = safe(steps)
        if message is None:
            continue
        minimal, minimal_message = shrink(steps, safe, message)
        failure = AssertionError(
            f"property failed (seed={label}): {message}; "
            f"original={list(steps)}; minimal={list(minimal)}; "
            f"minimal failure: {minimal_message}"
        )
        if violation_kind(minimal_message).startswith(f"{EXCEPTION_KIND}["):
            cause = next(
                (
                    exc
                    for exc in reversed(raised)
                    if f"{EXCEPTION_KIND}[{type(exc).__name__}]: {exc}" == minimal_message
                ),
                None,
            )
            if cause is not None:
                raise failure from cause
        raise failure
    return ran
