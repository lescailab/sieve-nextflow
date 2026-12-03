#!/usr/bin/env python3
"""Check that a provided null tensor matches the real tensor and the run's design.

A null written by sieve-create-null-baseline keeps the samples of the real
tensor and permutes only the labels. The run uses it only when:
  - _null_baseline_metadata.is_null_baseline is true;
  - sample IDs, their order and the case count equal the real tensor's;
  - apart from the labels, every sample (variants, genotypes, annotations,
    sex) and every other entry of the tensor equal the real tensor's, so that
    real and null attributions differ only through the permuted labels;
  - PC-adjusted design: the permutation is within PC strata, with the run's
    num_pcs and the same PC table (SHA-256);
  - unadjusted design: the permutation is unrestricted (nulls written before
    sieve 1.4.0 carry no permutation key and are unrestricted).
Exit status 1 with every failed condition on stderr otherwise.
"""

import argparse
import dataclasses
import hashlib
import math
import sys

import numpy as np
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


def same(a, b) -> bool:
    """Structural equality in which NaN equals NaN (annotations hold missing scores as NaN)."""
    if dataclasses.is_dataclass(a) and not isinstance(a, type):
        return type(a) is type(b) and all(
            same(getattr(a, f.name), getattr(b, f.name)) for f in dataclasses.fields(a))
    if isinstance(a, dict):
        return isinstance(b, dict) and a.keys() == b.keys() and all(same(a[k], b[k]) for k in a)
    if isinstance(a, (list, tuple)):
        return type(a) is type(b) and len(a) == len(b) and all(same(x, y) for x, y in zip(a, b))
    if isinstance(a, torch.Tensor):
        return (isinstance(b, torch.Tensor) and a.shape == b.shape and a.dtype == b.dtype
                and (torch.equal(a, b) or (a.is_floating_point() and torch.equal(a.isnan(), b.isnan())
                                           and torch.equal(a.nan_to_num(), b.nan_to_num()))))
    if isinstance(a, np.ndarray):
        return isinstance(b, np.ndarray) and a.shape == b.shape and (
            np.array_equal(a, b, equal_nan=a.dtype.kind == 'f'))
    if isinstance(a, float) and isinstance(b, float) and math.isnan(a) and math.isnan(b):
        return True
    return type(a) is type(b) and a == b


def without_label(sample):
    """The sample with its label set aside: the one field a null may change."""
    if dataclasses.is_dataclass(sample):
        return dataclasses.replace(sample, label=0)
    if isinstance(sample, dict):
        return {k: v for k, v in sample.items() if k != 'label'}
    return sample._replace(label=0)


def sample_id(sample):
    return sample['sample_id'] if isinstance(sample, dict) else sample.sample_id


def first_content_difference(real: dict, null: dict):
    """Name of the first entry, other than the labels, that differs between the tensors."""
    for key in real:
        if key == 'labels':
            continue
        if key not in null:
            return f'entry {key!r} missing'
        if key == 'samples':
            for index, (r, n) in enumerate(zip(real['samples'], null['samples'])):
                if not same(without_label(r), without_label(n)):
                    return f'sample {sample_id(r)!r} (position {index})'
        elif not same(real[key], null[key]):
            return f'entry {key!r}'
    extra = set(null) - set(real) - {'_null_baseline_metadata'}
    return f'extra entries {sorted(extra)}' if extra else None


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
    # Content is compared only when the samples line up; otherwise the ID check already fails.
    difference = first_content_difference(real, null) if null_ids == real_ids else 'not compared'
    rows.append(('content_except_labels', 'equal to the real tensor', difference is None))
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
                  'case_count': null_cases,
                  'content_except_labels': 'equal' if difference is None else f'differs: {difference}'})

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
