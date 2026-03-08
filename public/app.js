const form = document.getElementById("controls-form");
const refreshButton = document.getElementById("refresh-button");
const statusLine = document.getElementById("status-line");
const overview = document.getElementById("overview");
const assetSections = document.getElementById("asset-sections");
const recentTradesBody = document.getElementById("recent-trades-body");
const footerMeta = document.getElementById("footer-meta");

const numberFormat = new Intl.NumberFormat("en-US");
const currencyFormat = new Intl.NumberFormat("en-US", {
  style: "currency",
  currency: "USD",
  maximumFractionDigits: 0,
});
const dateFormat = new Intl.DateTimeFormat("en-US", {
  year: "numeric",
  month: "short",
  day: "numeric",
});

function formatDate(value) {
  if (!value) {
    return "n/a";
  }

  const date = new Date(value);
  return Number.isNaN(date.getTime()) ? value : dateFormat.format(date);
}

function formatMoney(value) {
  return currencyFormat.format(value || 0);
}

function buildQuery() {
  const params = new URLSearchParams();
  const pages = document.getElementById("pages-input").value || "3";
  const includeStock = document.getElementById("asset-stock").checked;
  const includeCrypto = document.getElementById("asset-crypto").checked;

  params.set("pages", pages);

  if (includeStock) {
    params.append("assetType", "stock");
  }

  if (includeCrypto) {
    params.append("assetType", "crypto");
  }

  return params;
}

function renderOverview(data) {
  const items = [
    ["Fetched trades", numberFormat.format(data.overview.fetchedTrades)],
    ["Buy disclosures", numberFormat.format(data.overview.buyCount)],
    ["Sell disclosures", numberFormat.format(data.overview.sellCount)],
    ["Issuers in view", numberFormat.format(data.overview.distinctIssuers)],
    ["Politicians in view", numberFormat.format(data.overview.distinctPoliticians)],
  ];

  overview.innerHTML = items
    .map(
      ([label, value]) => `
        <article class="metric-card">
          <p class="metric-label">${label}</p>
          <p class="metric-value">${value}</p>
        </article>
      `
    )
    .join("");
}

function renderSignalCards(items, negative = false) {
  if (!items.length) {
    return `<p class="empty">No strong signals in the current slice.</p>`;
  }

  return items
    .map(
      (item) => `
        <article class="signal-card ${negative ? "negative" : ""}">
          <div class="signal-head">
            <div>
              <h4>${item.ticker}</h4>
              <p class="signal-sub">${item.issuerName}</p>
            </div>
            <span class="pill ${negative ? "negative-pill" : "positive-pill"}">
              ${item.signalScore > 0 ? "+" : ""}${item.signalScore}
            </span>
          </div>
          <div class="signal-meta">
            <span>${item.buyCount} buys / ${item.sellCount} sells</span>
            <span>${item.distinctPoliticians} politicians</span>
          </div>
          <div class="signal-meta">
            <span>${item.sector || "unknown sector"}</span>
            <span>${formatMoney(item.netValue)}</span>
          </div>
          <p class="signal-reason">${item.rationale}</p>
        </article>
      `
    )
    .join("");
}

function renderMiniList(items, formatter) {
  if (!items.length) {
    return `<p class="empty">No data in this slice.</p>`;
  }

  return items
    .map(
      (item) => `
        <div class="mini-item">
          <span>${item.label}</span>
          <strong>${formatter(item)}</strong>
        </div>
      `
    )
    .join("");
}

function renderBarList(items) {
  if (!items.length) {
    return `<p class="empty">No sector mix available.</p>`;
  }

  const maxTrades = Math.max(...items.map((item) => item.trades), 1);

  return items
    .map(
      (item) => `
        <div class="bar-item">
          <div class="bar-meta">
            <span>${item.label}</span>
            <strong>${numberFormat.format(item.trades)}</strong>
          </div>
          <div class="bar-track">
            <div class="bar-fill" style="width:${(item.trades / maxTrades) * 100}%"></div>
          </div>
        </div>
      `
    )
    .join("");
}

function renderAssetSection(asset) {
  return `
    <section class="panel asset-panel">
      <div class="asset-heading">
        <div>
          <h2>${asset.assetType.toUpperCase()} feed</h2>
          <p>
            ${numberFormat.format(asset.fetchedTrades)} recent trades from ${asset.pagesFetched} pages.
            Source dataset: ${numberFormat.format(asset.sourceTradeCount)} trades across ${numberFormat.format(asset.sourceTotalPages)} pages.
          </p>
        </div>
        <div>
          <p>
            Window: ${formatDate(asset.earliestTradeDate)} to ${formatDate(asset.latestTradeDate)}.
            Avg. reporting gap: ${asset.averageReportingGap} days.
          </p>
        </div>
      </div>
      <div class="asset-grid">
        <div class="signal-column">
          <h3>Buy watchlist</h3>
          <div class="signal-stack">${renderSignalCards(asset.buyCandidates)}</div>
        </div>
        <div class="signal-column">
          <h3>Sell watchlist</h3>
          <div class="signal-stack">${renderSignalCards(asset.sellCandidates, true)}</div>
        </div>
        <div class="list-card">
          <h3>Active sectors</h3>
          <div class="bar-list">${renderBarList(asset.topSectors)}</div>
        </div>
      </div>
      <div class="asset-grid">
        <div class="list-card">
          <h3>Top politicians</h3>
          <div class="mini-list">
            ${renderMiniList(asset.topPoliticians, (item) => numberFormat.format(item.trades))}
          </div>
        </div>
        <div class="list-card">
          <h3>Most active issuers</h3>
          <div class="mini-list">
            ${renderMiniList(asset.topIssuers, (item) => `${item.buyCount + item.sellCount + item.exchangeCount + item.receiveCount} trades`)}
          </div>
        </div>
        <div class="list-card">
          <h3>Flow mix</h3>
          <div class="mini-list">
            ${renderMiniList(
              [
                { label: "Buys", trades: asset.buyCount },
                { label: "Sells", trades: asset.sellCount },
                { label: "Exchanges", trades: asset.exchangeCount },
                { label: "Received", trades: asset.receiveCount },
              ],
              (item) => numberFormat.format(item.trades)
            )}
          </div>
        </div>
      </div>
    </section>
  `;
}

function renderRecentTrades(items) {
  recentTradesBody.innerHTML = items
    .map(
      (item) => `
        <tr>
          <td>${item.assetType}</td>
          <td>${item.ticker}</td>
          <td>${item.issuerName}</td>
          <td>${item.politician}</td>
          <td class="${item.txType === "buy" ? "tx-buy" : item.txType === "sell" ? "tx-sell" : ""}">${item.txType}</td>
          <td>${formatMoney(item.value)}</td>
          <td>${formatDate(item.tradeDate)}</td>
          <td>${formatDate(item.publicationDate)}</td>
        </tr>
      `
    )
    .join("");
}

function renderFooter(data) {
  const noteText = data.notes.join(" ");
  footerMeta.textContent =
    `${noteText} Latest publication in view: ${formatDate(data.overview.latestPublication)}. ` +
    `Source: Capitol Trades.`;
}

async function loadData() {
  const params = buildQuery();
  const selectedAssets = params.getAll("assetType");

  if (!selectedAssets.length) {
    statusLine.textContent = "Select at least one asset type.";
    return;
  }

  refreshButton.disabled = true;
  statusLine.textContent = "Refreshing live data from Capitol Trades...";

  try {
    const response = await fetch(`/api/summary?${params.toString()}`);
    if (!response.ok) {
      throw new Error(`Request failed with ${response.status}`);
    }

    const data = await response.json();
    renderOverview(data);
    assetSections.innerHTML = data.assets.map(renderAssetSection).join("");
    renderRecentTrades(data.recentTrades);
    renderFooter(data);

    const assetLabel = data.assetTypes.join(", ");
    statusLine.textContent = `Updated ${assetLabel} from ${data.pagesFetched} page(s) per asset type.`;
  } catch (error) {
    statusLine.textContent = `Refresh failed: ${error.message}`;
    assetSections.innerHTML = `<section class="panel"><p class="empty">${error.message}</p></section>`;
    recentTradesBody.innerHTML = "";
  } finally {
    refreshButton.disabled = false;
  }
}

form.addEventListener("submit", (event) => {
  event.preventDefault();
  loadData();
});

loadData();
