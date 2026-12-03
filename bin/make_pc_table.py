#!/usr/bin/env python3
"""Turn a PLINK2 --score projection (.sscore) into the PC table read by --pc-map.

The columns become sample_id, PC1, PC2, ...: IID is renamed to sample_id, the
_AVG suffix PLINK2 adds to scored columns is removed, and each PC is centred
and scaled to unit sample standard deviation exactly as R scale() does,
because sieve-train uses the PCs as given. The first --num-pcs columns are kept.
"""

import argparse
import re
import sys
from fractions import Fraction

import numpy as np
import pandas as pd


def exact_sum(values: np.ndarray) -> float:
    """Sum rounded once to double, as R's extended-precision accumulator gives."""
    return float(sum((Fraction(float(v)) for v in values), Fraction(0)))


def r_scale(values: np.ndarray) -> np.ndarray:
    """R scale(): colMeans for the centre, sqrt(sum(v^2) / (n - 1)) for the scale.

    R accumulates both sums in extended precision and rounds once, and does
    every other operation in double precision; the steps follow that order so
    the output matches R to the last bit.
    """
    n = len(values)
    centre = float(sum((Fraction(float(v)) for v in values), Fraction(0)) / n)
    centred = values - centre
    scale = np.sqrt(exact_sum(centred * centred) / (n - 1))
    return centred / scale


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sscore", required=True, help="PLINK2 .sscore file")
    parser.add_argument("--num-pcs", type=int, required=True, help="Number of PCs to keep")
    parser.add_argument("--output", required=True, help="Output TSV")
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    sscore = pd.read_csv(args.sscore, sep="\t", dtype={"IID": str, "#IID": str})
    sscore.columns = [column.lstrip("#") for column in sscore.columns]
    id_column = "IID" if "IID" in sscore.columns else sscore.columns[1]
    pc_columns = [column for column in sscore.columns if re.match(r"^PC[0-9]+", column)]
    if not pc_columns:
        sys.exit(f"No PC columns in {args.sscore}")
    if args.num_pcs < 1 or args.num_pcs > len(pc_columns):
        sys.exit(f"--num-pcs {args.num_pcs} is outside 1..{len(pc_columns)}, the PCs in {args.sscore}")

    table = sscore[[id_column] + pc_columns].rename(columns={id_column: "sample_id"})
    table.columns = ["sample_id"] + [re.sub(r"_.*$", "", column) for column in pc_columns]
    for column in table.columns[1:]:
        table[column] = r_scale(table[column].to_numpy(dtype=float))

    table = table[["sample_id"] + [f"PC{i}" for i in range(1, args.num_pcs + 1)]]
    table.to_csv(args.output, sep="\t", index=False, float_format=None)
    return 0


if __name__ == "__main__":
    sys.exit(main())
