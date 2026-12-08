#!/usr/bin/env python3
"""One representative customer; durable request identities, read-only status, explicit recovery buy."""
import base64
from decimal import Decimal, ROUND_FLOOR
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import sys
import tempfile
import time
import urllib.error
import urllib.request
import uuid

ACCOUNT = 'A00500'
PORTS = {'order-service': 18090, 'order-state-service': 18091,
         'buying-power-service': 18092, 'exchange-gateway-simulator': 18093}


class StoryError(RuntimeError):
    pass


def require(condition, message):
    if not condition:
        raise StoryError(message)


def money(value):
    return Decimal(str(value))


def order_id(key):
    digest = bytearray(hashlib.md5(('datadog-dsm-demo:ORDER_ID:' + ACCOUNT + ':' + key).encode()).digest())
    digest[6] = (digest[6] & 15) | 48
    digest[8] = (digest[8] & 63) | 128
    return str(uuid.UUID(bytes=bytes(digest)))


def full_fill(order):
    executions = order.get('executions') or []
    return (order.get('status') == 'FILLED' and executions
            and order.get('cumulativeQuantity') == order.get('quantity')
            and sum(row['quantity'] for row in executions) == order['quantity'])


def reflected(order):
    return bool(full_fill(order) and all(row.get('buyingPowerReflectedAt') for row in order['executions']))


class Journey:
    """request(service, path, method='GET', body=None, headers=None) returns (status, JSON)."""
    def __init__(self, request, state, save=lambda: None, sleep=time.sleep, timeout=90):
        self.request, self.state, self.save = request, state, save
        self.sleep, self.timeout = sleep, timeout

    def get(self, service, path):
        status, body = self.request(service, path)
        require(status == 200 and body is not None, f'Inquiry unavailable ({service}, HTTP {status}); no new order sent.')
        return body

    def account(self):
        account = self.get('buying-power-service', '/internal/buying-power/accounts/' + ACCOUNT)
        require(account.get('accountId') == ACCOUNT, 'Account identity mismatch.')
        return account

    def quotes(self):
        return self.get('exchange-gateway-simulator', '/internal/market/quotes')

    def intent(self, name, body):
        require(name not in self.state, 'This order already has a saved identity; inspect status.')
        key = str(uuid.uuid4())
        self.state[name] = {'key': key, 'orderId': order_id(key), 'body': body, 'outcome': 'NOT_SENT'}
        self.save()  # Before crossing the HTTP boundary.
        return self.state[name]

    def send(self, intent):
        # Every invocation can submit at most once. A lost response is resolved by inquiry.
        require(intent['outcome'] == 'NOT_SENT', 'Order already attempted; query its original identity.')
        intent['outcome'] = 'UNKNOWN'
        self.save()
        try:
            status, body = self.request('order-service', '/orders', method='POST', body=intent['body'],
                                        headers={'Idempotency-Key': intent['key']})
        except (OSError, ValueError, TimeoutError):
            return self.resolve(intent)
        return self.record(intent, status, body)

    def record(self, intent, status, body):
        body = body if isinstance(body, dict) else {}
        require(not body.get('orderId') or body['orderId'] == intent['orderId'], 'Order identity mismatch; stop and investigate.')
        if status == 202 and body.get('status') == 'ACCEPTED':
            intent['outcome'] = 'ACCEPTED'
        elif status == 422 and body.get('code') == 'INSUFFICIENT_BUYING_POWER':
            intent['outcome'] = 'REJECTED_BUYING_POWER'
        elif status in (400, 409, 422, 429) and body.get('code'):
            intent['outcome'] = 'REJECTED_OTHER'
        else:
            intent['outcome'] = 'UNKNOWN'
        intent['httpStatus'], intent['response'] = status, body
        self.save()
        return intent['outcome']

    def resolve(self, intent):
        status, body = self.request('order-service', '/orders/' + intent['orderId'])
        return self.record(intent, status, body)

    def observe(self, intent):
        status, body = self.request('order-state-service', '/internal/orders/' + intent['orderId'])
        if status == 404:
            return None
        require(status == 200 and isinstance(body, dict), 'Order projection unavailable; no new order sent.')
        expected = intent['body']
        require(all(body.get(k) == expected[k] for k in ('accountId', 'symbol', 'side', 'quantity')),
                'Saved order does not match the current environment; stop and investigate.')
        return body

    def wait_fill(self, intent):
        deadline = time.monotonic() + self.timeout
        while True:
            order = self.observe(intent)
            if order and full_fill(order):
                return order
            if order and order.get('status') == 'EXPIRED':
                raise StoryError('Representative order expired; inspect status. No replacement order was sent.')
            if time.monotonic() >= deadline:
                raise StoryError('Order is still pending; use status. No replacement order was sent.')
            self.sleep(.5)

    def purchase(self, sale):
        proceeds = sum(money(row['price']) * row['quantity'] for row in sale['executions'])
        before = money(self.state['cashBeforeSale'])
        budget = before + proceeds * Decimal('.97')
        # MARKET buys reserve at the day's upper limit, independently of actual fill price.
        for quote in sorted(self.quotes(), key=lambda q: money(q['upperLimit'])):
            if quote['symbol'] == self.state['sale']['body']['symbol']:
                continue
            price = money(quote['upperLimit'])
            quantity = min(int((budget / (price * 100)).to_integral_value(rounding=ROUND_FLOOR)) * 100, 1_000_000)
            if quantity >= 100 and before < price * quantity <= budget and price * quantity <= 500_000_000:
                return {'accountId': ACCOUNT, 'symbol': quote['symbol'], 'side': 'BUY', 'orderType': 'MARKET',
                        'quantity': quantity, 'limitPrice': None, 'demoScenarioId': 'representative-switch-trade'}
        raise StoryError('Existing cash/positions cannot produce a purchase requiring this sale; use a prepared demo epoch.')

    def start(self):
        require('sale' not in self.state, 'This story already exists; use status or buy, or a new state file for a new story.')
        account = self.account()
        require(money(account['reservedAmountJpy']) == 0 and all(p['reservedQuantity'] == 0 for p in account['sellable']),
                'Representative account has outstanding reservations; inspect before starting.')
        available = {p['symbol']: p['sellableQuantity'] for p in account['sellable']}
        quotes = [q for q in self.quotes() if available.get(q['symbol'], 0) >= 100 and not q.get('limitDown')]
        require(quotes, 'Representative account has no available shares; use a prepared demo epoch.')
        quote = max(quotes, key=lambda q: money(q['lastPrice']))
        self.state['cashBeforeSale'] = str(account['buyingPowerJpy'])
        sale = self.intent('sale', {'accountId': ACCOUNT, 'symbol': quote['symbol'], 'side': 'SELL',
                                  'orderType': 'MARKET', 'quantity': 100,
                                  'demoScenarioId': 'representative-switch-trade'})
        require(self.send(sale) == 'ACCEPTED', 'Sale outcome is not accepted; inspect status. No replacement order sent.')
        observed = self.wait_fill(sale)
        self.state['saleAcceptedAt'] = observed['acceptedAt']
        self.state['saleProceedsJpy'] = str(sum(money(row['price']) * row['quantity'] for row in observed['executions']))
        self.save()
        first = self.intent('firstBuy', self.purchase(observed))
        self.send(first)
        return self.status()

    def status(self):
        result = {'accountId': ACCOUNT, 'cashBeforeSale': self.state.get('cashBeforeSale'),
                  'saleProceedsJpy': self.state.get('saleProceedsJpy'), 'account': self.account(), 'orders': {}}
        for name in ('sale', 'firstBuy', 'recoveryBuy'):
            if name not in self.state:
                continue
            intent = self.state[name]
            # Inquiry only, including for NOT_SENT/UNKNOWN. Never POST from status.
            status, response = self.request('order-service', '/orders/' + intent['orderId'])
            projection = self.observe(intent)
            result['orders'][name] = {'orderId': intent['orderId'], 'savedOutcome': intent['outcome'],
                                      'intakeHttpStatus': status, 'intake': response, 'projection': projection}
        return result

    def buy(self):
        require('sale' in self.state and 'firstBuy' in self.state, 'Start and inspect the original story first.')
        sale = self.observe(self.state['sale'])
        require(sale and sale.get('acceptedAt') == self.state.get('saleAcceptedAt'),
                'Original sale is missing or belongs to another epoch; no new order sent.')
        first = self.state['firstBuy']
        require(self.resolve(first) == 'REJECTED_BUYING_POWER',
                'The first buy is not definitively rejected for buying power; no new order sent.')
        require(reflected(sale), 'Sale proceeds are not fully reflected yet; wait and run status.')
        if 'recoveryBuy' in self.state:
            # Resume observation, never send a second recovery purchase.
            self.resolve(self.state['recoveryBuy'])
            return self.status()
        account = self.account()
        require(money(account['reservedAmountJpy']) == 0 and all(p['reservedQuantity'] == 0 for p in account['sellable']),
                'Representative account has outstanding reservations; no new order sent.')
        recovery = self.intent('recoveryBuy', self.purchase(sale))
        if self.send(recovery) == 'ACCEPTED':
            self.wait_fill(recovery)
        return self.status()


class HttpClient:
    def __init__(self, token):
        self.token = token
        self.http = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    def __call__(self, service, path, method='GET', body=None, headers=None):
        request_headers = {'Authorization': 'Bearer ' + self.token, 'Content-Type': 'application/json'}
        request_headers.update(headers or {})
        request = urllib.request.Request(f'http://127.0.0.1:{PORTS[service]}' + path, method=method,
                                        headers=request_headers, data=None if body is None else json.dumps(body).encode())
        try:
            with self.http.open(request, timeout=8) as response:
                return response.status, json.load(response)
        except urllib.error.HTTPError as error:
            data = error.read()
            return error.code, json.loads(data) if data else None



def print_summary(result):
    account = result['account']
    print(f"代表口座 {ACCOUNT} | 現在の買付余力 {account['buyingPowerJpy']} 円 | 拘束中 {account['reservedAmountJpy']} 円")
    if result.get('saleProceedsJpy') is not None:
        print(f"売却約定代金 {result['saleProceedsJpy']} 円")
    labels = {'sale': '売却注文', 'firstBuy': '最初の買付', 'recoveryBuy': '復旧後の新しい買付'}
    for name, item in result['orders'].items():
        projected = item['projection']
        intake = item.get('intake') or {}
        if intake.get('code') == 'INSUFFICIENT_BUYING_POWER':
            outcome = '買付余力不足で拒否'
        elif projected and full_fill(projected):
            outcome = '全部約定 / ' + ('買付余力へ反映済み' if reflected(projected) else '買付余力への反映待ち')
        elif projected:
            outcome = '約定状況 ' + projected['status']
        else:
            outcome = '受付状況 ' + str(intake.get('status', item['savedOutcome']))
        print(f"{labels[name]}: {outcome} | order_id={item['orderId']}")
    first = result['orders'].get('firstBuy', {})
    if (first.get('intake') or {}).get('code') == 'INSUFFICIENT_BUYING_POWER' and 'recoveryBuy' not in result['orders']:
        print('通常運転へ復旧し、売却代金の反映後に buy を実行すると、新しい買付注文を1件だけ送信します。')
    elif 'firstBuy' in result['orders'] and 'recoveryBuy' not in result['orders']:
        print('最初の買付が余力不足で拒否されたことを確認できません。今回は想定した障害の実演結果ではありません。')


def main():
    require(len(sys.argv) == 3 and sys.argv[1] in ('start', 'status', 'buy'), 'Use the switch-trade-demo wrapper.')
    binding = {name: os.environ.get('BROKERAGE_STORY_' + name.upper(), '')
               for name in ('context', 'namespace', 'namespace_uid')}
    require(all(binding.values()), 'Run through the Kubernetes context-checking wrapper.')
    token = os.environ.get('BROKERAGE_DEMO_OPERATOR_TOKEN')
    if not token:
        token = base64.b64decode(json.load(sys.stdin)['data']['operator-token'], validate=True).decode('ascii')
    require(re.fullmatch(r'[A-Za-z0-9_-]{43,128}', token), 'Missing or invalid operator credential.')
    digest = hashlib.sha256(json.dumps(binding, sort_keys=True).encode()).hexdigest()[:16]
    directory = Path(tempfile.gettempdir()) / ('brokerage-story-' + str(os.getuid()))
    directory.mkdir(mode=0o700, exist_ok=True)
    info = directory.lstat()
    require(stat.S_ISDIR(info.st_mode) and info.st_uid == os.getuid() and stat.S_IMODE(info.st_mode) == 0o700,
            'State directory must be private and owned by this user.')
    path = Path(sys.argv[2]) if sys.argv[2] else directory / (digest + '.json')
    require(path.is_absolute(), 'State file must be an absolute path outside tracked project content.')
    project = Path(__file__).resolve().parents[1]
    require(not path.resolve().is_relative_to(project), 'Keep private story state outside the repository.')
    flags = os.O_RDWR | os.O_NOFOLLOW
    if sys.argv[1] == 'start':
        flags |= os.O_CREAT | os.O_EXCL
    with os.fdopen(os.open(path, flags, 0o600), 'r+') as file:
        info = os.fstat(file.fileno())
        require(stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid() and stat.S_IMODE(info.st_mode) == 0o600,
                'State file must be private and owned by this user.')
        fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
        raw = file.read()
        state = json.loads(raw) if raw else {'version': 1, 'binding': binding, 'accountId': ACCOUNT}
        require(state.get('binding') == binding and state.get('accountId') == ACCOUNT and state.get('version') == 1,
                'State does not belong to this namespace/context.')

        def save():
            file.seek(0)
            json.dump(state, file, indent=2)
            file.truncate()
            file.flush()
            os.fsync(file.fileno())

        save()
        story = Journey(HttpClient(token), state, save)
        print('Representative customer state: ' + str(path))
        result = getattr(story, sys.argv[1])()
        print_summary(result)


if __name__ == '__main__':
    try:
        main()
    except (StoryError, OSError, ValueError, KeyError) as error:
        print('Representative story stopped: ' + str(error), file=sys.stderr)
        sys.exit(1)
