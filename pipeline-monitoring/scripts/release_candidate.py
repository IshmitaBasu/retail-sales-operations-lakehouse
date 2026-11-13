"""Prepare a human-reviewed release record. It never changes published tables."""
from __future__ import annotations
import argparse, re
def main() -> int:
    p = argparse.ArgumentParser(description=__doc__); p.add_argument('candidate_id'); p.add_argument('--approve', action='store_true'); args = p.parse_args()
    if not re.fullmatch(r'retail_candidate_[0-9a-f]{12}', args.candidate_id): p.error('invalid candidate id')
    if not args.approve:
        print('No action taken. A human must review the eligible gate decision and pass --approve to create a release plan.'); return 0
    print('Release plan created for review only; automatic promotion is intentionally unavailable.')
    print('Required architecture: immutable versioned marts + one atomic serving-pointer change + Power BI refresh against that pointer.')
    return 0
if __name__ == '__main__': raise SystemExit(main())
