#!/usr/bin/env python3
"""Fail when a module output is neither consumed nor published.

Every named output (`emit:`) of every process under modules/, other than `versions`,
must be read as `<ALIAS>.out.<emit>` in a workflow or subworkflow, through at least one
of the names the process is included under. The check is per process, not per alias:
an output read under one alias passes for every other alias of the same process. An
output read nowhere is never published: it stays in the work directory only.

Usage: check_module_emits.py [PIPELINE_DIR]
"""
import re
import sys
from pathlib import Path

root = Path(sys.argv[1] if len(sys.argv) > 1 else '.').resolve()

PROCESS_RE = re.compile(r'^process\s+(\w+)\s*\{', re.M)
EMIT_RE = re.compile(r'\bemit:\s*(\w+)')
INCLUDE_RE = re.compile(r'include\s*\{([^}]*)\}\s*from\s*[\'"]([^\'"]+)[\'"]')

# process name -> (module file, emits other than versions)
processes = {}
for module in sorted((root / 'modules').rglob('main.nf')):
    if '/tests/' in module.as_posix():
        continue
    text = module.read_text()
    match = PROCESS_RE.search(text)
    if not match:
        continue
    output = re.search(r'^\s*output:\s*$(.*?)^\s*(?:when|script|exec|shell|stub):\s*$', text, re.M | re.S)
    emits = EMIT_RE.findall(output.group(1)) if output else []
    processes[match.group(1)] = (module, [e for e in emits if e != 'versions'])

# process name -> names it is included under; consumer texts
aliases = {name: set() for name in processes}
consumers = [root / 'main.nf'] + sorted((root / 'workflows').rglob('*.nf')) + sorted((root / 'subworkflows').rglob('main.nf'))
consumers = [c for c in consumers if c.exists() and '/tests/' not in c.as_posix()]
texts = {c: c.read_text() for c in consumers}
for consumer, text in texts.items():
    for names, source in INCLUDE_RE.findall(text):
        target = (consumer.parent / source).resolve()
        target = target if target.suffix == '.nf' else target.with_suffix('.nf')
        for entry in names.split(';'):
            parts = entry.split()
            if not parts:
                continue
            original, alias = parts[0], parts[2] if len(parts) == 3 and parts[1] == 'as' else parts[0]
            if original in processes and processes[original][0] == target:
                aliases[original].add(alias)

all_text = '\n'.join(texts.values())
problems = []
for name, (module, emits) in sorted(processes.items()):
    if not aliases[name]:
        continue  # module not used by the pipeline
    for emit in emits:
        if not any(re.search(rf'\b{re.escape(alias)}\.out\.{re.escape(emit)}\b', all_text) for alias in aliases[name]):
            problems.append(f'{name}.out.{emit} ({module.relative_to(root)}): neither consumed nor published')

for problem in problems:
    print(problem)
checked = sum(len(e) for n, (_, e) in processes.items() if aliases[n])
print(f'{checked} module outputs checked, {len(problems)} unread', file=sys.stderr)
sys.exit(1 if problems else 0)
