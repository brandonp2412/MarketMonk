# MarketMonk IBKR proxy

This directory contains a standalone Go, read-only bridge between MarketMonk and Interactive Brokers.

The HTTP interface consumed by MarketMonk is the same for both supported backends:

- `GET /v1/health`
- `GET /v1/portfolio`
- `GET /v1/historical?symbol=AAPL&years=10`
- `GET /v1/intraday?symbol=AAPL&days=1`
- `GET /v1/performance?period=1M`
- `GET /v1/intraday/portfolio?days=1`
- `GET /v1/trades?days=3650`

Every request requires `Authorization: Bearer <MARKET_MONK_IBKR_TOKEN>`. The bridge exposes no order endpoint and rejects POST requests.

## Native TWS / IB Gateway backend

This is the recommended backend for a normal TWS or IB Gateway installation. Set `IBKR_BACKEND=native`, then point `IBKR_TWS_HOST` and `IBKR_TWS_PORT` at the socket API. IB Gateway live accounts normally use port `4001`; TWS and paper installations can use different ports.

MarketMonk uses [ibapi](https://github.com/scmhub/ibapi) for IBKR's documented TWS socket protocol. The bridge only issues read requests for managed accounts, account values, portfolio updates, contract details and historical bars. For defense in depth, enable **Read-Only API** in TWS / IB Gateway itself as well.

IBKR documents `updatePortfolio` as providing position size, market price, market value, average cost, daily unrealized P/L, and daily realized P/L. Those values are normalized into MarketMonk's existing `/v1/portfolio` response.

The native backend can also request daily `TRADES` historical bars for current stock positions. MarketMonk requests between one and ten years, uses regular trading hours, and routes through `SMART` when a portfolio contract does not include an API routing exchange. Historical availability follows the market-data permissions on the IBKR username. MarketMonk falls back to Yahoo for unheld symbols or when IBKR historical data is unavailable. PortfolioAnalyst performance history is not exposed by the native TWS socket API, so the native backend keeps current portfolio/history reads on TWS but delegates `/v1/performance` to the configured Client Portal Gateway. This keeps live NAV/positions on TWS while using IBKR's broker-calculated NAV and TWR for performance.

Official IBKR documentation:

- https://www.interactivebrokers.com/docs/tws-api/doc/introduction
- https://www.interactivebrokers.com/docs/tws-api/doc/account-portfolio-data/account-updates/receiving-account-updates
- https://www.interactivebrokers.com/docs/tws-api/doc/account-portfolio-data/account-updates/account-value-keys
- https://interactivebrokers.github.io/tws-api/historical_bars.html
- https://interactivebrokers.github.io/tws-api/historical_data.html
- https://interactivebrokers.github.io/tws-api/historical_limitations.html

The Go dependencies are pinned in `go.mod` and `go.sum`.

## Client Portal backend

The original Client Portal Web API backend remains available with `IBKR_BACKEND=client_portal`. It uses only documented portfolio endpoints:

- `GET /portfolio/accounts`
- `GET /portfolio2/{accountId}/positions`
- `GET /portfolio/{accountId}/summary`
- `GET /portfolio/{accountId}/ledger`
- `GET /iserver/marketdata/history`
- `POST /pa/performance`

The PortfolioAnalyst response is normalized into daily account NAV plus IBKR's cumulative time-weighted return series. Retail Client Portal Gateway authentication still requires the normal browser login and periodic reauthentication according to IBKR's supported flow.

Official IBKR documentation:

- https://www.interactivebrokers.com/docs/web-api/v1/endpoints/portfolio/portfolio-accounts
- https://www.interactivebrokers.com/docs/web-api/v1/endpoints/portfolio/positions-new
- https://www.interactivebrokers.com/docs/web-api/v1/endpoints/portfolio/portfolio-summary
- https://www.interactivebrokers.com/docs/web-api/v1/endpoints/portfolio/portfolio-ledger
- https://www.interactivebrokers.com/docs/web-api/authentication/sessions

## Run

Build the standalone executable (no Python runtime or CGO required):

```bash
cd server
CGO_ENABLED=0 go build -trimpath -o market-monk-ibkr .
# Raspberry Pi (64-bit), from another Linux machine:
GOOS=linux GOARCH=arm64 CGO_ENABLED=0 go build -trimpath -o market-monk-ibkr .
```

To update the Pi bridge, run `server/deploy/app.sh` on Glass with the `server/`
changes committed. It tests, cross-compiles, copies only the binary to Pi,
restarts both proxy services and restores the previous binary if they do not
stay up. Pi never builds from source.

Copy `ibkr-proxy.env.example` to a protected environment file, set a random `MARKET_MONK_IBKR_TOKEN` of at least 32 characters, and configure the backend. `IBKR_ACCOUNT_ID` is optional when the Gateway exposes exactly one account; set it when the username can see multiple accounts.

Start the bridge:

```bash
set -a
. ./ibkr-proxy.env
set +a
./market-monk-ibkr
```

The default listener is `127.0.0.1:8091`. Put HTTPS or a private VPN in front of it for access from a phone. Do not expose the plain HTTP listener directly to the internet.

## API

`GET /v1/health` connects to the selected IBKR backend and verifies that the configured account is visible. With no configured account ID, a single visible account is selected automatically; multiple visible accounts require `IBKR_ACCOUNT_ID`.

`GET /v1/portfolio` returns a normalized read-only snapshot containing the masked account ID, summary values, ledger values, and current positions with quantity, average cost, current market price/value, daily realized P/L, daily unrealized P/L, currency, exchange, and contract ID when supplied by IBKR.

`GET /v1/historical?symbol=AAPL&years=10` is available for a current stock position visible to the selected backend. `years` must be from 1 through 10. It returns daily OHLCV bars and the contract currency. The endpoint remains read-only and the service still exposes no order route.

`GET /v1/intraday?symbol=AAPL&days=1` returns OHLCV bars with UTC ISO 8601 timestamps, the contract currency, and `interval`. The only accepted `days` values are `1` (the default, one-minute bars) and `5` (15-minute bars over the last week). Both backends use the username's market-data permissions. Set `IBKR_INTRADAY_REGULAR_HOURS=true` to exclude extended-hours bars; by default, the checked-in proxy includes extended hours. The native backend requests `formatDate=2` to preserve UTC bar timestamps. The Client Portal backend requests `period=1d&bar=1min` or `period=1w&bar=15min`.

These requests return the currently available history rather than opening a streaming subscription. If the market is closed, the available bars may belong to the preceding trading session. Missing subscriptions or unavailable history produce an error; MarketMonk then tries Yahoo. Deploy the updated proxy to enable this endpoint on an existing installation.

Intraday API references:

- https://www.interactivebrokers.com/docs/tws-api/doc/market-data-historical/historical-bars/requesting-historical-bars
- https://www.interactivebrokers.com/docs/web-api/v1/endpoints/market-data/historical-market-data

`GET /v1/performance?period=1Y` returns NAV plus cumulative TWR data via native Flex reporting or the configured Client Portal Gateway. The proxy accepts `12M` as a compatibility alias for `1Y`.

## systemd

`market-monk-ibkr.service` is an example hardened unit. It expects:

- application: `/opt/market-monk-ibkr/market-monk-ibkr`
- environment: `/etc/market-monk-ibkr.env`
- unprivileged account: `market-monk-ibkr`

## Tests

```bash
cd server
go test -race ./...
go vet ./...
```

Native TWS requests share a connection lock for the full connect/read/disconnect cycle. This prevents overlapping portfolio and historical requests from opening simultaneous connections with the configured client ID, which TWS rejects with error 326.

`GET /v1/intraday/portfolio?days=1|5` returns `series` for all held stocks plus per-symbol `errors`. It shares one native TWS session, or one Client Portal account/positions lookup, across the batch. Authentication and range validation match `/v1/intraday`; individual endpoints remain available for stock charts and older app versions.


## Persistent cache and migration

When `MARKET_MONK_IBKR_STATE_DIR` and `IBKR_ACCOUNT_ID` are configured, the proxy reuses the existing per-account SQLite response cache (`marketmonk-proxy-cache.sqlite3`) for daily history and trades. Historical cache entries are refreshed after 15 minutes during US market hours or six hours otherwise, with a seven-day stale grace. Trades refresh after two minutes during market hours or 30 minutes otherwise, with bounded stale grace. Live native portfolio and intraday data are not stored in this cache. Existing `refresh=1` warmer requests remain supported. Flex performance reporting reads and updates the existing `ibkr-state.sqlite3` cache.

## Independent Flex reporting

Set `IBKR_FLEX_TOKEN_FILE`, `IBKR_FLEX_QUERY_ID`, `IBKR_FLEX_TRADES_QUERY_ID`, `IBKR_ACCOUNT_ID` and `MARKET_MONK_IBKR_STATE_DIR` to enable native Flex reports. Keep the token in a protected MarketMonk-owned file. Set `IBKR_BASE_CURRENCY` to your account base currency. Optional `IBKR_FLEX_TRADES_START_DATE` limits the requested historical range, and `IBKR_FLEX_TRADES_CACHE_FILE` selects the compatible existing JSON cache. `MARKET_MONK_IBKR_PERFORMANCE_SOURCE=flex` selects Flex; `client_portal` selects the Web API.

The Go executable fetches and parses Flex XML itself; there are no subprocess adapters or LumiBot/Python requirements. It preserves the existing response, performance and execution caches. One linked-account performance report refreshes all six supported periods in one SQLite transaction, refusing to overwrite newer dated history.

Scheduled jobs:

- `market-monk-ibkr refresh-performance`: fetch and cache linked-account NAV and TWR.
- `market-monk-ibkr warm-history`: refresh trades and historical charts through the local authenticated API.
- `market-monk-ibkr refresh-trades [days]`: refresh the account's Flex execution cache directly (default 3650).

For migration, retain the existing state directory and cache files, replace the external helper configuration with the Flex settings above, and set `IBKR_INTRADAY_REGULAR_HOURS=true` if retaining the November 2026 deployed service's candle policy.

IBKR reference: https://www.interactivebrokers.com/campus/ibkr-api-page/flex-web-service/
