"""Levenshtein mesafesi ile hatalı OCR plakalarını içerideki araçlarla eşleştirme."""
from __future__ import annotations

from typing import Iterable, Sequence


def levenshtein(a: str, b: str) -> int:
    if a == b:
        return 0
    if not a:
        return len(b)
    if not b:
        return len(a)
    if len(a) < len(b):
        a, b = b, a
    previous = list(range(len(b) + 1))
    for i, ca in enumerate(a, start=1):
        current = [i]
        for j, cb in enumerate(b, start=1):
            current.append(
                min(
                    previous[j] + 1,  # silme
                    current[j - 1] + 1,  # ekleme
                    previous[j - 1] + (ca != cb),  # değiştirme
                )
            )
        previous = current
    return previous[-1]


def find_candidates(
    plate: str,
    active_plates: Iterable[str],
    max_distance: int = 1,
    limit: int = 3,
) -> list[tuple[str, int]]:
    """`plate`'e mesafesi <= max_distance olan plakaları (plaka, mesafe) olarak döndürür."""
    plate = (plate or "").upper()
    seen: set[str] = set()
    scored: list[tuple[str, int]] = []
    for candidate in active_plates:
        if not candidate or candidate in seen:
            continue
        seen.add(candidate)
        # Uzunluk farkı zaten max_distance'tan büyükse hesaplamaya gerek yok
        if abs(len(candidate) - len(plate)) > max_distance:
            continue
        dist = levenshtein(plate, candidate.upper())
        if dist <= max_distance:
            scored.append((candidate, dist))
    scored.sort(key=lambda x: (x[1], x[0]))
    return scored[:limit]


def best_match(plate: str, active_plates: Sequence[str], max_distance: int = 1) -> str | None:
    found = find_candidates(plate, active_plates, max_distance, limit=1)
    return found[0][0] if found else None
