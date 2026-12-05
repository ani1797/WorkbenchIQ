#!/usr/bin/env python3
"""Create the persona document analyzers that have no dedicated setup script
(underwritingAnalyzer, lifeHealthClaimsAnalyzer, claimsAnalyzer) using the app's own client code.
Idempotent: existing analyzers are left alone unless --force is given.
Env: AZURE_CONTENT_UNDERSTANDING_ENDPOINT, AZURE_CONTENT_UNDERSTANDING_USE_AZURE_AD=true (az login / managed identity).
"""
import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from app.config import load_settings  # noqa: E402
from app.content_understanding_client import (  # noqa: E402
    create_or_update_custom_analyzer,
    get_analyzer,
)

PERSONAS = {
    "underwritingAnalyzer": "underwriting",
    "lifeHealthClaimsAnalyzer": "life_health_claims",
    "claimsAnalyzer": "claims",
}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--force", action="store_true", help="recreate existing analyzers")
    args = parser.parse_args()
    cu = load_settings().content_understanding
    failed = 0
    for analyzer_id, persona in PERSONAS.items():
        try:
            if not args.force and get_analyzer(cu, analyzer_id):
                print(f"= {analyzer_id}: exists")
                continue
            create_or_update_custom_analyzer(
                cu, analyzer_id=analyzer_id, persona_id=persona,
                description=f"Custom {persona} analyzer", force_recreate=args.force,
            )
            print(f"+ {analyzer_id}: created")
        except Exception as exc:  # noqa: BLE001
            failed += 1
            print(f"! {analyzer_id}: {exc}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
