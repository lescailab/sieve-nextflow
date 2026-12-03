#!/usr/bin/env python3
"""Check that a provided null tensor matches the real tensor and the run's design.

A null written by sieve-create-null-baseline keeps the samples of the real
tensor and permutes only the labels. The run uses it only when:
  - _null_baseline_metadata.is_null_baseline is true;
  - sample IDs, their order and the case count equal the real tensor's;
  - PC-adjusted design: the permutation is within PC strata, with the run's
    num_pcs and the same PC table (SHA-256);
  - unadjusted design: the permutation is unrestricted (nulls written before
    sieve 1.4.0 carry no permutation key and are unrestricted).
Exit status 1 with every failed condition on stderr otherwise.
"""

import argparse
import hashlib
import sys

import torch

STRATIFIED = 'within strata of PC-based case propensity'


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--real', required=True, help='Real preprocessed tensor (.pt)')
    parser.add_argument('--null', required=True, help='Null tensor to check (.pt)')
    parser.add_argument('--design', required=True, choices=['pc', 'none'])
    parser.add_argument('--pc-map', default=None, help='PC table of the run (PC-adjusted design)')
    parser.add_argument('--num-pcs', type=int, default=0)
    parser.add_argument('--report', required=True, help='Output report (TSV)')
    return parser.parse_args()


def sha256(path: str) -> str:
    digest = hashlib.sha256()
    with open(path, 'rb') as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def main() -> int:
    args = parse_args()
    real = torch.load(args.real, weights_only=False)
    null = torch.load(args.null, weights_only=False)
    meta = null.get('_null_baseline_metadata', {}) if isinstance(null, dict) else {}

    real_ids = [s.sample_id for s in real['samples']]
    null_ids = [s.sample_id for s in null.get('samples', [])] if isinstance(null, dict) else []
    real_cases = sum(int(s.label) for s in real['samples'])
    null_cases = sum(int(s.label) for s in null.get('samples', [])) if isinstance(null, dict) else -1
    permutation = meta.get('permutation', 'unrestricted')

    rows = [
        ('is_null_baseline', True, meta.get('is_null_baseline') is True),
        ('sample_ids_and_order', f'the {len(real_ids)} samples of the real tensor, same order', null_ids == real_ids),
        ('case_count', real_cases, null_cases == real_cases),
    ]
    if args.design == 'pc':
        run_sha = sha256(args.pc_map)
        rows += [
            ('permutation', STRATIFIED, permutation == STRATIFIED),
            ('num_pcs', args.num_pcs, meta.get('num_pcs') == args.num_pcs),
            ('pc_map_sha256', run_sha, meta.get('pc_map_sha256') == run_sha),
        ]
        found = {'permutation': permutation, 'num_pcs': meta.get('num_pcs'), 'pc_map_sha256': meta.get('pc_map_sha256')}
    else:
        rows.append(('permutation', 'unrestricted', permutation == 'unrestricted'))
        found = {'permutation': permutation}
    if len(null_ids) != len(real_ids):
        ids_found = f'{len(null_ids)} samples'
    else:
        mismatch = next((i for i, (a, b) in enumerate(zip(null_ids, real_ids)) if a != b), None)
        ids_found = (f'{len(null_ids)} samples' if mismatch is None else
                     f'{null_ids[mismatch]!r} at position {mismatch}, where the real tensor has {real_ids[mismatch]!r}')
    found.update({'is_null_baseline': meta.get('is_null_baseline'), 'sample_ids_and_order': ids_found,
                  'case_count': null_cases})

    with open(args.report, 'w') as handle:
        handle.write('check\trequired\tfound\tpass\n')
        for name, required, passed in rows:
            handle.write(f'{name}\t{required}\t{found.get(name)}\t{passed}\n')

    failed = [(name, required) for name, required, passed in rows if not passed]
    for name, required in failed:
        print(f'ERROR: null tensor {args.null}: {name} is {found.get(name)!r}, the run requires {required!r}',
              file=sys.stderr)
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
