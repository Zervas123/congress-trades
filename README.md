# Capitol Trades Signal Desk

This repository contains a zero-dependency PowerShell web app that:

- fetches live trade disclosures from Capitol Trades
- summarizes recent stock and crypto activity
- surfaces heuristic buy and sell watchlists based on recent disclosure flow

The watchlists are informational signals only. They are not investment advice.

## Run

From this folder:

```powershell
powershell -ExecutionPolicy Bypass -File .\server.ps1 -Port 8080
```

Then open:

```text
http://localhost:8080
```

## Notes

- The app pulls data from `https://www.capitoltrades.com/trades`.
- It fetches stock and crypto pages separately so the UI can keep asset types labeled correctly.
- Page fetches are cached in memory for 2 minutes to avoid unnecessary repeat requests while refreshing the dashboard.
