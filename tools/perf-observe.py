#!/usr/bin/env python3
"""Observe the running WM without moving windows unless --columns is supplied."""
import argparse
import itertools
import json
from pathlib import Path
import runpy
import shutil
import subprocess
import tempfile
import time

HERE = Path(__file__).resolve().parent
perf = runpy.run_path(str(HERE / 'perf-workload.py'))


def intersection(a, b):
    x, y = max(a[0], b[0]), max(a[1], b[1])
    w = min(a[0] + a[2], b[0] + b[2]) - x
    h = min(a[1] + a[3], b[1] + b[3]) - y
    return (x, y, max(0, w), max(0, h))


def summarize(data, area, expected):
    samples = data['samples']
    if len(samples) < 2:
        raise ValueError('not enough WindowServer samples')
    gaps = [(b['ns'] - a['ns']) / 1e6 for a, b in zip(samples, samples[1:])]
    sizes = [s['footprint'] for s in samples]
    wall = data['wallNS']
    energy = data.get('energyNJ')
    row = dict(seconds=wall / 1e9, samples=len(samples), max_gap_ms=max(gaps),
               p50_gap_ms=perf['median'](gaps), cpu_pct=100 * data['cpuTicks'] * perf['TICKS_TO_NS'][0] / wall,
               observer_cpu_pct=100 * data['observerCPU'] / wall,
               sampled_peak_mib=max(sizes) / 2**20, delta_mib=(sizes[-1] - sizes[0]) / 2**20,
               avg_mw=1000 * energy / wall if energy else None,
               energy_unavailable=None if energy else 'counter did not advance')
    if not expected:
        return row
    invalid = hits = peak = eligible = 0
    area_max = duration = 0.0
    command = data.get('commandNS')
    initial = None
    baseline_changed = False
    first = last = None
    for i, sample in enumerate(samples):
        frames = sample['frames']
        clipped = [intersection(box, area) for box in frames.values()]
        visible = [box for box in clipped if box[2] > 1 and box[3] > 1]
        if len(frames) != expected or any(min(f[2:]) <= 0 for f in frames.values()):
            invalid += 1
        if len(visible) >= 2:
            eligible += 1
        pairs = 0
        for a, b in itertools.combinations(visible, 2):
            _, _, w, h = intersection(a, b)
            if w * h > 0:
                pairs += 1
                area_max = max(area_max, w * h)
        if pairs:
            hits += 1
            peak = max(peak, pairs)
            if i + 1 < len(samples):
                duration += (samples[i + 1]['ns'] - sample['ns']) / 1e6
        if command is not None:
            if sample['ns'] <= command:
                if initial is not None and initial != frames:
                    baseline_changed = True
                initial = frames
            elif frames != initial and first is None:
                first = sample['ns']
            if i and sample['ns'] > command and frames != samples[i - 1]['frames']:
                last = sample['ns']
    row.update(incomplete_samples=invalid, comparable_samples=eligible,
               overlap_samples=hits if eligible else None, max_pairs=peak if eligible else None,
               max_overlap_pt2=area_max if eligible else None, estimated_overlap_ms=duration if eligible else None)
    if command is not None:
        stable = (not invalid and not baseline_changed and initial and first and last and samples[-1]['frames'] != initial
                  and samples[-1]['ns'] - last >= 200_000_000)
        row['first_change_ms'] = (first - command) / 1e6 if stable else None
        row['last_change_ms'] = (last - command) / 1e6 if stable else None
    return row


def status(cli, monitor):
    data = json.loads(subprocess.check_output([cli, 'status'], timeout=5))
    display = next((m for m in data['monitors'] if m['id'] == monitor), None)
    if not display or display['publicationSuspended'] or data['overviewOpen']:
        raise SystemExit('need a connected, active display outside overview')
    workspace = next(w for w in display['workspaces'] if w['active'])
    ids = [n for column in workspace['columns'] for n in column]
    if workspace['grid'] != 'on' or len(set(ids)) != len(ids) or not ids:
        raise SystemExit('need a nonempty tiled workspace with grid on')
    area = tuple(display['workArea'][k] for k in ('x', 'y', 'width', 'height'))
    return data['executablePath'], display['visibleColumns'], area, workspace['id'], ids


def app_counters(pids):
    counters = {}
    for pid in pids:
        try:
            counters[pid] = perf['rusage'](pid)
        except OSError:
            counters[pid] = None
    return counters


def measure(probe, pid, server, seconds, hz, ids, command, area, owners):
    args = [probe, 'observe', str(pid), str(seconds), str(hz), ','.join(map(str, ids)), *command]
    ws = perf['ps_cpu_ms'](server)
    before = app_counters(set(owners.values()))
    start = time.monotonic()
    raw = json.loads(subprocess.check_output(args, timeout=seconds + 10))
    elapsed = time.monotonic() - start
    after = app_counters(before)
    ws_delta = perf['ps_cpu_ms'](server) - ws
    row = summarize(raw, area, len(ids))
    if ids and any(owners.get(k) != v for k, v in raw['owners'].items()):
        raise SystemExit('window ownership changed during measurement')
    row['windowserver_cpu_pct'] = ws_delta / (10 * elapsed)
    row['app_cpu_pct_by_pid'] = {
        pid: (perf['cpu_ms'](after[pid]) - perf['cpu_ms'](info)) / (10 * elapsed)
        if info and after[pid] and info.proc_start_abstime == after[pid].proc_start_abstime else None
        for pid, info in before.items()
    }
    return raw, row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--cli', default='wm')
    parser.add_argument('--monitor', required=True, type=int)
    parser.add_argument('--out', required=True, type=Path)
    parser.add_argument('--seconds', type=int, default=10, choices=range(2, 601), metavar='2..600')
    parser.add_argument('--hz', type=int, default=30, choices=range(1, 121), metavar='1..120')
    parser.add_argument('--repeat', type=int, default=1)
    parser.add_argument('--columns', type=int, choices=(2, 3, 4), help='actively resize real windows and restore column count')
    args = parser.parse_args()
    cli = shutil.which(args.cli)
    if not cli or args.repeat < 1:
        parser.error('need a working CLI and positive repeat count')
    saved = status(cli, args.monitor)
    executable, count, area, workspace, ids = saved
    if args.columns and (args.hz < 10 or len(ids) < 2 or args.columns == count):
        parser.error('column latency requires at least 10 Hz, two tiles and a different column count')
    pid = perf['pid_for_executable'](executable)
    server = perf['windowserver_pid']()
    if not server:
        raise SystemExit('WindowServer not found')
    perf['calibrate']()
    args.out.mkdir(parents=True, exist_ok=False, mode=0o700)
    failed = False
    with tempfile.TemporaryDirectory() as tmp:
        probe = Path(tmp) / 'probe'
        subprocess.run(['swiftc', '-O', HERE / 'perf-workload.swift', '-o', probe], check=True)
        probe_data = subprocess.check_output([probe, 'observe', str(pid), '1', '5', ','.join(map(str, ids))], timeout=10)
        owners = json.loads(probe_data)['owners']
        if set(owners) != set(map(str, ids)):
            raise SystemExit('WindowServer cannot see every active tile; select a fully visible workspace')
        for rep in range(1, args.repeat + 1):
            phases = ['control', 'observe'] if rep % 2 else ['observe', 'control']
            if args.columns:
                phases.append('columns')
            for phase in phases:
                if status(cli, args.monitor) != saved:
                    raise SystemExit('display or workspace changed before measurement')
                command = [cli, 'columns', str(args.columns), '--monitor', str(args.monitor)] if phase == 'columns' else []
                try:
                    raw, row = measure(probe, pid, server, args.seconds, args.hz,
                                       [] if phase == 'control' else ids, command, area, owners)
                    after = status(cli, args.monitor)
                    if after[0] != executable or after[1] != (args.columns if command else count) or after[2:] != saved[2:]:
                        raise SystemExit('workspace changed or command did not take effect')
                finally:
                    if command and status(cli, args.monitor)[1] == args.columns:
                        subprocess.run([cli, 'columns', str(count), '--monitor', str(args.monitor)], check=True, timeout=5)
                        time.sleep(0.6)
                        if status(cli, args.monitor) != saved:
                            raise SystemExit('could not verify restoration')
                row.update(phase=phase, repeat=rep, daemon_pid=pid, executable=executable, monitor=args.monitor,
                           timebase_ns_per_tick=perf['TICKS_TO_NS'][0], work_area=area,
                           workspace=workspace, hz=args.hz, target=args.columns if command else None)
                (args.out / f'{rep}-{phase}.json').write_text(json.dumps(dict(summary=row, raw=raw)))
                print(json.dumps(row, sort_keys=True), flush=True)
                failed |= bool(row.get('incomplete_samples') or (command and row['last_change_ms'] is None))
    return int(failed)


if __name__ == '__main__':
    raise SystemExit(main())
