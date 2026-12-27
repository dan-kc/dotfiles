import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[3]

# Keeps one claim in $FAKE/claim, and whether the simulator is on in $FAKE/booted. While $FAKE/orphaned
# exists, the claim has lost its session. $FAKE/interrupt-close makes the next close do that, and
# $FAKE/slow-close gives a test time to interrupt it.
AGENT_DEVICE = r'''#!/usr/bin/env python3
import json, os, sys, time
from pathlib import Path
fake = Path(os.environ['FAKE'])
args = sys.argv[1:]
(fake / 'agent-env').write_text(json.dumps(dict(os.environ)))
claim, booted, orphaned = fake / 'claim', fake / 'booted', fake / 'orphaned'
value = lambda flag: args[args.index(flag) + 1]
with open(fake / 'calls', 'a') as calls:
    calls.write(' '.join(args) + '\n')
session = value('--session') if '--session' in args else Path(sys.argv[0]).parent.name
if args[0] == 'open':
    deadline = time.time() + int(value('--wait')) / 1000
    while claim.exists() and claim.read_text() != session:
        if time.time() > deadline:
            print(json.dumps({'error': {'code': 'DEVICE_IN_USE', 'details': {'owner': {'session': claim.read_text()}}}}))
            sys.exit(1)
        time.sleep(0.05)
    claim.write_text(session)
    orphaned.unlink(missing_ok=True)
    booted.touch()
if args[0] == 'close':
    if (fake / 'slow-close').exists():
        time.sleep(1)
    if (fake / 'interrupt-close').exists():
        (fake / 'interrupt-close').unlink()
        orphaned.touch()
    if orphaned.exists():
        print(json.dumps({'error': {'code': 'SESSION_NOT_FOUND'}}))
        sys.exit(1)
    if claim.exists() and claim.read_text() == session:
        claim.unlink()
        if '--shutdown' in args:
            booted.unlink()
if args[:2] == ['device', 'status']:
    claims = [{'owner': {'session': claim.read_text()}}] if claim.exists() else []
    print(json.dumps({'data': {'claims': claims}}))
else:
    print('{}')
'''

XCRUN = r'''#!/bin/bash
echo "xcrun $*" >> "$FAKE/calls"
if [[ "$*" == *"delete all" ]]; then rm -r "$HOME/Library/Developer/XCTestDevices/"*; fi
if [[ "$*" == *booted && -f "$FAKE/booted" ]]; then echo "iPhone (DEVICE) (Booted)"; fi
'''


def build():
    expression = r'''
      let
        flake = builtins.getFlake (toString ./.);
        pkgs = flake.inputs.nixpkgs.legacyPackages.${builtins.currentSystem};
      in import ./home/platforms/darwin/sim-claim.nix {
        inherit pkgs;
        device = "DEVICE";
        xcrun = "xcrun-fake";
      }
    '''
    package = subprocess.check_output(
        ['nix', 'build', '--impure', '--no-link', '--print-out-paths', '--expr', expression],
        cwd=ROOT, text=True).strip()
    return str(Path(package) / 'bin/sim-claim')


class SimClaimTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.command = build()

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve()
        self.bound = self.root / 't3-agent' / 'agent-device'
        for path, text in [(self.root / 'bin/agent-device', AGENT_DEVICE), (self.bound, AGENT_DEVICE),
                           (self.root / 'bin/xcrun-fake', XCRUN),
                           # Real viewers on this Mac must not decide the outcome.
                           (self.root / 'bin/pgrep', '#!/bin/bash\n[[ -f "$FAKE/watched" ]]\n')]:
            path.parent.mkdir(exist_ok=True)
            path.write_text(text)
            path.chmod(0o755)
        self.env = dict(HOME=str(self.root), FAKE=str(self.root),
                        PATH=f"{self.root}/bin:{os.environ['PATH']}")
        self.queue = self.root / '.local/state/sim-claim/queue/DEVICE'

    def start(self, *args):
        process = subprocess.Popen([self.command, *map(str, args)], env=self.env, cwd=self.root, text=True,
                                   stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                   start_new_session=True)
        self.addCleanup(self.kill_group, process)
        return process

    def kill_group(self, process):
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):  # macOS refuses to signal a group of zombies
            pass
        process.communicate()

    def run_claim(self, *args):
        process = self.start(*args)
        out, err = process.communicate(timeout=30)
        return process.returncode, out, err

    def eventually(self, condition, message):
        deadline = time.time() + 15
        while time.time() < deadline:
            if condition():
                return
            time.sleep(0.05)
        self.fail(message)

    def hold(self, name='held'):
        process = self.start('--', 'bash', '-c', f'touch {name}; while [[ ! -f {name}.stop ]]; do sleep 0.1; done')
        self.eventually((self.root / name).exists, 'never took the simulator')
        return process

    def claimed(self):
        return (self.root / 'claim').exists()

    def calls(self):
        return (self.root / 'calls').read_text()

    def test_command_result_and_release(self):
        status, out, err = self.run_claim('--', 'bash', '-c', 'echo "$SIM_CLAIM_UDID"; exit 7')
        self.assertEqual((status, out), (7, 'DEVICE\n'), err)
        self.assertFalse(self.claimed())
        self.assertEqual(list(self.queue.iterdir()), [])

    def test_test_mode_picks_the_simulator_without_clones(self):
        _, out, err = self.run_claim('--test', 'echo', '-only-testing:A')
        self.assertEqual(out, '-only-testing:A -destination platform=iOS Simulator,id=DEVICE '
                              '-parallel-testing-enabled NO test-without-building\n', err)

    def test_clones_are_refused_for_any_command(self):
        _, out, err = self.run_claim('--', 'echo', '-parallel-testing-enabled', 'YES')
        self.assertEqual(out, '-parallel-testing-enabled NO\n', err)

    def test_daemon_does_not_inherit_a_nix_shell(self):
        self.env.update(SDKROOT='/nix/sdk', DEVELOPER_DIR='/nix/sdk')
        self.run_claim('--', 'true')
        agent_env = json.loads((self.root / 'agent-env').read_text())
        self.assertTrue(agent_env['PATH'].startswith('/usr/bin:'))
        self.assertNotEqual(agent_env.get('SDKROOT'), '/nix/sdk')
        self.assertNotIn('/nix', agent_env['DEVELOPER_DIR'])

    def test_stray_clones_are_deleted(self):
        clone = self.root / 'Library/Developer/XCTestDevices/0AD1-42B'
        clone.mkdir(parents=True)
        self.run_claim('--', 'true')
        self.assertFalse(clone.exists())

    def test_runs_take_turns_in_order(self):
        self.hold()
        second = self.start('--', 'bash', '-c', 'echo second >> order')
        self.eventually(lambda: len(list(self.queue.iterdir())) == 1, 'second never queued')
        third = self.start('--', 'bash', '-c', 'echo third >> order')
        self.eventually(lambda: len(list(self.queue.iterdir())) == 2, 'third never queued')
        self.assertFalse((self.root / 'order').exists())
        (self.root / 'held.stop').touch()
        second.communicate(timeout=30)
        third.communicate(timeout=30)
        self.assertEqual((self.root / 'order').read_text(), 'second\nthird\n')

    def test_killed_waiter_leaves_the_queue(self):
        self.hold()
        waiter = self.start('--', 'true')
        self.eventually(lambda: list(self.queue.iterdir()), 'waiter never queued')
        os.kill(waiter.pid, signal.SIGKILL)
        waiter.wait()
        (self.root / 'held.stop').touch()
        status, _, err = self.run_claim('--timeout', 10, '--', 'true')
        self.assertEqual(status, 0, err)

    def test_killed_sim_claim_holds_until_its_command_ends(self):
        holder = self.hold()
        os.kill(holder.pid, signal.SIGKILL)
        holder.wait()
        status, _, _ = self.run_claim('--timeout', 1, '--', 'true')
        self.assertEqual(status, 75)
        (self.root / 'held.stop').touch()
        self.eventually(lambda: not self.claimed(), 'claim outlived the run')

    def test_next_run_recovers_from_a_killed_process_group(self):
        holder = self.hold()
        os.killpg(holder.pid, signal.SIGKILL)
        holder.wait()
        self.assertTrue(self.claimed())
        status, _, err = self.run_claim('--timeout', 10, '--', 'true')
        self.assertEqual(status, 0, err)
        self.assertIn('left when it was killed', err)

    def test_next_run_recovers_a_claim_without_a_session(self):
        (self.root / 'claim').write_text('sim-claim-project-1')
        (self.root / 'orphaned').touch()
        status, _, err = self.run_claim('--timeout', 10, '--', 'true')
        self.assertEqual(status, 0, err)
        self.assertIn('sim-claim-project-1 left when it was killed', err)
        self.assertFalse(self.claimed())

    def test_interrupted_close_is_retried(self):
        (self.root / 'interrupt-close').touch()
        status, _, err = self.run_claim('--', 'true')
        self.assertEqual(status, 0, err)
        self.assertFalse(self.claimed())

    def test_release_survives_killing_the_process_group(self):
        (self.root / 'slow-close').touch()
        holder = self.hold()
        holder.terminate()
        self.eventually(lambda: '\nclose ' in self.calls(), 'never started releasing')
        os.killpg(holder.pid, signal.SIGKILL)
        self.eventually(lambda: not self.claimed(), 'release died with the run')

    def test_terminating_stops_the_command_and_releases(self):
        holder = self.hold()
        holder.terminate()
        holder.communicate(timeout=10)
        self.assertEqual(holder.returncode, 143)
        self.assertFalse(self.claimed())

    def test_agent_keeps_the_simulator_and_blocks_tests(self):
        status, _, err = self.run_claim('--open', self.bound, 'dev.keone.app', '--relaunch')
        self.assertEqual(status, 0, err)
        self.assertEqual((self.root / 'claim').read_text(), 't3-agent')
        self.assertIn('open dev.keone.app --relaunch', self.calls())
        status, _, err = self.run_claim('--timeout', 1, '--', 'true')
        self.assertEqual(status, 75)
        self.assertIn('behind t3-agent', err)
        self.assertEqual((self.root / 'claim').read_text(), 't3-agent')

    def test_timed_out_agent_keeps_its_place(self):
        self.hold()
        status, _, _ = self.run_claim('--timeout', 1, '--open', self.bound, 'dev.keone.app')
        self.assertEqual(status, 75)
        self.start('--', 'true')
        self.eventually(lambda: len(list(self.queue.iterdir())) == 2, 'run never queued')
        (self.root / 'held.stop').touch()
        status, _, err = self.run_claim('--timeout', 10, '--open', self.bound, 'dev.keone.app')
        self.assertEqual(status, 0, err)
        self.assertNotIn('position 2', err)

    def test_simulator_returns_to_how_it_was_found(self):
        booted = self.root / 'booted'
        self.run_claim('--', 'true')
        self.assertFalse(booted.exists())
        booted.touch()
        self.run_claim('--', 'true')
        self.assertTrue(booted.exists())

    def test_watched_simulator_stays_on(self):
        (self.root / 'watched').touch()
        self.run_claim('--', 'true')
        self.assertTrue((self.root / 'booted').exists())

    def test_last_run_in_line_shuts_down(self):
        self.hold()
        waiter = self.start('--', 'bash', '-c', 'test -f booted')
        self.eventually(lambda: list(self.queue.iterdir()), 'waiter never queued')
        (self.root / 'held.stop').touch()
        waiter.communicate(timeout=30)
        self.assertEqual(waiter.returncode, 0)
        self.assertEqual(self.calls().count('--shutdown'), 1)
        self.assertFalse((self.root / 'booted').exists())


if __name__ == '__main__':
    unittest.main()
