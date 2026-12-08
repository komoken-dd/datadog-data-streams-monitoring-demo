"""Representative story safety: actual business preconditions and ambiguous HTTP outcomes."""
import copy
import importlib.util
import os
import secrets
import socket
import subprocess
import tempfile
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location('switch_trade_demo', ROOT / 'scripts/switch-trade-demo.py')
story = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(story)


class FakeBrokerage:
    def __init__(self):
        self.calls = []
        self.orders = {}
        self.recovered = False
        self.lost_sale_response = False
        self.missing_sale = False
        self.busy = False

    def __call__(self, service, path, method='GET', body=None, headers=None):
        self.calls.append((service, path, method, body, headers))
        if path == '/internal/buying-power/accounts/A00500':
            return 200, {'accountId': 'A00500', 'buyingPowerJpy': 1250000 if self.recovered else 0,
                         'reservedAmountJpy': 0, 'sellable': [
                             {'symbol': 'D105', 'quantity': 3000, 'sellableQuantity': 2900,
                              'reservedQuantity': 100 if self.busy else 0}]}
        if path == '/internal/market/quotes':
            return 200, [{'symbol': 'D105', 'lastPrice': 12500, 'upperLimit': 15500, 'limitDown': False},
                         {'symbol': 'D103', 'lastPrice': 980, 'upperLimit': 1130, 'limitDown': False}]
        if method == 'POST':
            identity = story.order_id(headers['Idempotency-Key'])
            accepted = body['side'] == 'SELL' or self.recovered
            self.orders[identity] = (copy.deepcopy(body), accepted)
            if body['side'] == 'SELL' and self.lost_sale_response:
                raise TimeoutError('response lost after acceptance')
            return ((202, {'orderId': identity, 'status': 'ACCEPTED'}) if accepted else
                    (422, {'code': 'INSUFFICIENT_BUYING_POWER'}))
        identity = path.rsplit('/', 1)[-1]
        if identity not in self.orders or self.missing_sale:
            return 404, None
        order, accepted = self.orders[identity]
        if service == 'order-service':
            return ((202, {'orderId': identity, 'status': 'ACCEPTED'}) if accepted else
                    (422, {'code': 'INSUFFICIENT_BUYING_POWER'}))
        if not accepted:
            return 404, None
        return 200, {**order, 'orderId': identity, 'status': 'FILLED', 'acceptedAt': '2026-12-09T01:00:00Z',
                     'cumulativeQuantity': order['quantity'], 'executions': [
                         {'quantity': order['quantity'], 'price': 12500 if order['side'] == 'SELL' else 980,
                          'buyingPowerReflectedAt': '2026-12-09T01:01:00Z' if self.recovered else None}]}

    def posts(self):
        return [call for call in self.calls if call[2] == 'POST']


class RepresentativeStoryTest(unittest.TestCase):
    def setUp(self):
        self.api = FakeBrokerage()
        self.state = {}
        self.snapshots = []
        self.journey = story.Journey(self.api, self.state,
                                     save=lambda: self.snapshots.append(copy.deepcopy(self.state)),
                                     sleep=lambda seconds: None, timeout=0)

    def test_sale_rejection_and_explicit_new_recovery_order(self):
        blocked = self.journey.start()
        self.assertEqual('REJECTED_BUYING_POWER', blocked['orders']['firstBuy']['savedOutcome'])
        self.assertFalse(story.reflected(blocked['orders']['sale']['projection']))
        self.assertEqual(2, len(self.api.posts()))
        rejected = self.state['firstBuy']['orderId']
        self.api.recovered = True
        recovered = self.journey.buy()
        self.assertTrue(story.full_fill(recovered['orders']['recoveryBuy']['projection']))
        self.assertNotEqual(rejected, self.state['recoveryBuy']['orderId'])
        self.assertEqual(3, len(self.api.posts()))
        self.assertTrue(story.reflected(recovered['orders']['sale']['projection']))

    def test_purchase_requires_actual_sale_and_stays_within_proceeds(self):
        self.journey.start()
        purchase = self.state['firstBuy']['body']
        quote = next(q for q in self.api('exchange-gateway-simulator', '/internal/market/quotes')[1]
                     if q['symbol'] == purchase['symbol'])
        reserved = story.money(quote['upperLimit']) * purchase['quantity']
        self.assertEqual('MARKET', purchase['orderType'])
        self.assertIsNone(purchase['limitPrice'])
        self.assertGreater(reserved, story.money(self.state['cashBeforeSale']))
        self.assertLessEqual(reserved, story.money(self.state['saleProceedsJpy']) * story.money('.97'))
        self.assertNotEqual(self.state['sale']['body']['symbol'], purchase['symbol'])
        self.assertEqual(0, purchase['quantity'] % 100)

    def test_identity_and_unknown_are_saved_before_crossing_http_boundary(self):
        original = self.api
        def request(service, path, **kwargs):
            if kwargs.get('method') == 'POST':
                intent = self.state['sale'] if kwargs['body']['side'] == 'SELL' else self.state['firstBuy']
                self.assertEqual('UNKNOWN', self.snapshots[-1][
                    'sale' if kwargs['body']['side'] == 'SELL' else 'firstBuy']['outcome'])
                self.assertEqual(story.order_id(intent['key']), intent['orderId'])
            return original(service, path, **kwargs)
        self.journey.request = request
        self.api.lost_sale_response = True
        self.journey.start()
        self.assertEqual('ACCEPTED', self.state['sale']['outcome'])
        self.assertEqual(2, len(self.api.posts()))

    def test_unknown_response_never_creates_a_replacement(self):
        intent = self.journey.intent('sale', {'accountId': 'A00500', 'symbol': 'D105', 'side': 'SELL', 'quantity': 100})
        self.journey.request = lambda service, path, **kwargs: (503, {'code': 'RESERVATION_OUTCOME_PENDING'})
        self.assertEqual('UNKNOWN', self.journey.send(intent))
        with self.assertRaisesRegex(story.StoryError, 'already attempted'):
            self.journey.send(intent)
        with self.assertRaisesRegex(story.StoryError, 'already exists'):
            self.journey.start()

    def test_status_is_read_only_and_repeated_recovery_buy_does_not_resubmit(self):
        self.journey.start()
        before = len(self.api.posts())
        self.journey.status()
        self.assertEqual(before, len(self.api.posts()))
        self.api.recovered = True
        self.journey.buy()
        recovery_id = self.state['recoveryBuy']['orderId']
        self.journey.buy()
        self.assertEqual(recovery_id, self.state['recoveryBuy']['orderId'])
        self.assertEqual(3, len(self.api.posts()))

    def test_missing_original_sale_after_reset_blocks_new_purchase(self):
        self.journey.start()
        self.api.recovered = True
        self.api.missing_sale = True
        with self.assertRaisesRegex(story.StoryError, 'another epoch'):
            self.journey.buy()
        self.assertEqual(2, len(self.api.posts()))

    def test_pending_reflection_blocks_recovery_purchase(self):
        self.journey.start()
        with self.assertRaisesRegex(story.StoryError, 'not fully reflected'):
            self.journey.buy()
        self.assertEqual(2, len(self.api.posts()))

    def test_accepted_first_buy_cannot_be_replaced_by_recovery_buy(self):
        self.api.recovered = True
        self.journey.start()
        with self.assertRaisesRegex(story.StoryError, 'not definitively rejected'):
            self.journey.buy()
        self.assertEqual(2, len(self.api.posts()))

    def test_busy_account_fails_without_creating_a_sell(self):
        self.api.busy = True
        with self.assertRaisesRegex(story.StoryError, 'outstanding reservations'):
            self.journey.start()
        self.assertFalse(self.api.posts())

    def test_missing_fill_observation_times_out_without_new_order(self):
        self.journey.observe = lambda intent: None
        with self.assertRaisesRegex(story.StoryError, 'still pending'):
            self.journey.start()
        self.assertEqual(1, len(self.api.posts()))
        self.assertNotIn('firstBuy', self.state)


class RepresentativeWrapperTest(unittest.TestCase):
    def setUp(self):
        self.private = tempfile.TemporaryDirectory(prefix='story-wrapper-test-')
        self.addCleanup(self.private.cleanup)
        self.directory = Path(self.private.name)
        self.calls = self.directory / 'calls'
        self.state = self.directory / 'state.json'
        self.environment = {key: os.environ[key] for key in ('PATH', 'HOME', 'TMPDIR') if key in os.environ}
        self.environment.update({
            'PATH': str(self.directory) + os.pathsep + os.environ['PATH'],
            'STORY_TEST_CALLS': str(self.calls),
            'STORY_TEST_CONTEXT': 'kind-brokerage-demo',
            'BROKERAGE_DEMO_OPERATOR_TOKEN': secrets.token_hex(32),
        })
        self.command('kubectl', """#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STORY_TEST_CALLS"
if [[ "$*" == 'config current-context' ]]; then
  echo "$STORY_TEST_CONTEXT"
elif [[ "$*" == *'get namespace'* ]]; then
  echo 'test-namespace-uid'
elif [[ "$*" == *'port-forward'* ]]; then
  exit 1
else
  echo 'unexpected kubectl operation' >&2
  exit 99
fi
""")

    def command(self, name, contents):
        path = self.directory / name
        path.write_text(contents)
        path.chmod(0o700)

    def run_wrapper(self):
        result = subprocess.run([str(ROOT / 'scripts/switch-trade-demo'), 'kind', 'start', str(self.state)],
                                cwd=ROOT, env=self.environment, capture_output=True, text=True, timeout=10)
        self.assertNotEqual(0, result.returncode)
        self.assertFalse(self.state.exists(), 'A refused target must not create request state')
        calls = self.calls.read_text() if self.calls.exists() else ''
        self.assertNotIn('get secret', calls)
        return result, calls

    def test_wrong_context_stops_before_forwards_or_credentials(self):
        self.environment['STORY_TEST_CONTEXT'] = 'another-cluster'
        result, calls = self.run_wrapper()
        self.assertIn('expected Kubernetes context', result.stderr)
        self.assertNotIn('port-forward', calls)
        self.assertNotIn('get namespace', calls)

    def test_each_occupied_local_port_stops_before_any_forward(self):
        for port in range(18090, 18094):
            with self.subTest(port=port):
                with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as server:
                    try:
                        server.bind(('127.0.0.1', port))
                    except OSError:
                        self.skipTest('Another process already uses a representative-story port')
                    server.listen(1)
                    result, calls = self.run_wrapper()
                self.assertIn('occupied or unavailable local story port', result.stderr)
                self.assertNotIn('port-forward', calls)
                self.assertNotIn('get namespace', calls)

    def test_dead_forward_cannot_pass_an_unrelated_successful_health_probe(self):
        # The fake health probe succeeds after kubectl has exited. The wrapper
        # must recheck its own child rather than continue toward credentials.
        self.command('curl', '#!/usr/bin/env bash\nsleep .2\nexit 0\n')
        result, calls = self.run_wrapper()
        self.assertIn('exited', result.stderr)
        self.assertEqual(1, calls.count('port-forward'))


if __name__ == '__main__':
    unittest.main()
