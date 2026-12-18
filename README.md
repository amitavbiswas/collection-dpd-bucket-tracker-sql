<!-- house-style -->
<div align="center">

<a href="https://amitavbiswas.github.io/work/collection-tracker.html"><img src="screenshots/output-1.png" alt="Money due per day and how it was collected" width="100%"></a>

# Collection Tracker with DPD Buckets (MySQL)

<p><b>For each due date, follows the money until it is collected and shows how late it came, in days-past-due buckets.</b></p>

<p><img src="https://img.shields.io/badge/MySQL-8-ffb547?style=flat-square&labelColor=070b1a&logo=mysql&logoColor=white" alt="MySQL 8">
<img src="https://img.shields.io/badge/SQL-one%20statement%2C%2022%20steps-ffb547?style=flat-square&labelColor=070b1a" alt="SQL one statement, 22 steps">
<img src="https://img.shields.io/badge/BI-Metabase-ffb547?style=flat-square&labelColor=070b1a&logo=metabase&logoColor=white" alt="BI Metabase"></p>

<p><a href="https://amitavbiswas.github.io/work/collection-tracker.html">Case study</a> &nbsp;·&nbsp; <a href="#how-it-works">How it works</a> &nbsp;·&nbsp; <a href="#run-it-yourself">Run it yourself</a> &nbsp;·&nbsp; <a href="COLUMNS.md">Columns</a></p>

</div>

---

| At a glance | |
|---|---|
| **Query** | one SQL statement, 22 steps |
| **Output** | 23 columns, one row per due date |
| **Buckets** | on time, 1-3, 4-6, 7-9, 10+ days late, pending |
| **Database** | MySQL 8 |

A daily report for an invoice finance business. For each due date it follows the money until it is collected, and shows **how late** it came.

DPD means "days past due": the number of days between the due date and the payment.

One SQL statement, 22 steps, 23 output columns, MySQL 8.

## The business problem

A collection rate alone does not say much. Two days can both reach 90% collected, while one was paid on time and the other needed a week of follow-up.

The collection team needs to know, for each due date:

- How much was due, and how much was already paid early?
- How much came on time?
- How much came 1 to 3, 4 to 6, 7 to 9, or 10 or more days late?
- How much is still pending?
- How much cash arrived on that calendar day, and what is the total overdue balance?

## The rule that must always hold

Every taka due on a date sits in exactly one place:

```text
P_Amnt = 0 DPD + DPD 1-3 + DPD 4-6 + DPD 7-9 + DPD 10+ + Still Pend
```

For 5 December in the screenshots: 785,707 + 359,162.88 + 155,175 + 0 + 0 + 256,325 = 1,556,369.88.

## How it works

```mermaid
flowchart TD
    A[Invoices] --> C[Due date and amount<br/>steps 0 to 1]
    B[Payments] --> D[Payment day, principal, late fee, extra<br/>steps 2 to 4]
    C --> D
    C --> E[Early, on time or missed<br/>steps 5 to 7]
    D --> E
    E --> F[Days late for each payment<br/>steps 8 to 11]
    F --> G[Totals by due date and cash day<br/>steps 12 to 14]
    G --> H[Running overdue balance<br/>steps 15 to 21]
    G --> I[One row per day<br/>step 22]
    H --> I
```

| Steps | What they do |
|---|---|
| 0 to 1 | Find the due date and the amount to collect for each invoice |
| 2 to 4 | Date each payment, then split it into principal, late fee and extra entries |
| 5 to 7 | Work out what was paid early, paid on the due date, and missed |
| 8 to 11 | Give each late payment its DPD, and cap it at what was still owed |
| 12 to 14 | Add up by due date, and by the day the cash arrived |
| 15 to 21 | Build the overdue balance, with pending late fees, as a running total |
| 22 | Final output, one row per day |

## Business rules in the query

- **1 AM rule.** A payment entered between 00:00 and 00:59 counts for the previous day.
- **Start of credit.** Bank-funded invoices start on the bank approval date. All others start on the delivery date.
- **1 taka tolerance.** An invoice with less than 1 taka left counts as paid.
- **Late fee.** 0.3% of the due amount for each day late. It stops building up on the first late payment.
- **Duplicate entries.** Money beyond the amount due and the late fee is kept apart, so it does not raise the collected amount.
- **Written-off invoices.** Closed but unpaid invoices do not count as missed.
- **Due today is not overdue.** An invoice joins the overdue balance on the day after its due date.

## Problems solved along the way

| Version | Problem | Fix |
|---|---|---|
| v2 | Disbursements were searched again for every invoice | Group them once, then join |
| v3 | Bank-funded invoices with no approval time were dropped, even when money had come in | Use the delivery date for those invoices |
| v4 | Payments were dated by the invoice's last payment, so earlier part payments landed on the wrong day | Date each payment by its own entry |
| v5 | Invoices not yet approved were counted | Keep only invoices approved by both the supplier and head office |
| v6 | Money paid before the due date was missing from the DPD view | Add early payments to the amount due and to 0 DPD |

The v6 fix is easy to see on 11 December. Nothing was paid on the due date itself, but 511,212.50 had been paid early. Without the fix, that money would not appear in this view.

**MySQL techniques used:** CTEs with named columns, window functions over grouped sums, a running balance, a late fee worked out from daily totals with `to_days()` instead of one row per invoice per day, and `limit` inside CTEs to stop MySQL from merging and recomputing them.

## Output

The screenshots show the live report for 5 to 13 December 2026, in taka. The report is grouped by day, so it holds no customer or supplier details.

**Collected against due, still pending, and cash received each day**

![Total collected, still pending and cash received](screenshots/output-2.png)
**Overdue balance, and the early and on-time split behind 0 DPD**

![Overdue balance and early or on-time split](screenshots/output-3.png)
How to read it:

- **Recent days always look worse.** 12 December has had only one day for late payments to arrive, so its pending share will still fall.
- **Cash received can be above 100% of the amount due.** Cash includes late payments for earlier due dates.

The column order in the screenshots was set in the dashboard. Every column is explained in [COLUMNS.md](COLUMNS.md).

## Run it yourself

You need MySQL 8. The sample data is made up.

```bash
mysql -u root -p < sample/sample_data.sql
mysql -u root -p dpd_tracker_demo < collection_dpd_bucket.sql
```

The sample has 17 situations, such as a part payment, a payment at 00:30, a duplicate entry and a written-off invoice. The table `sample_expected` lists what each due date should show.

## How it was tested

- All 17 sample situations gave the expected result on 5 different run dates, including a year end and a leap day.
- A separate Python calculation, written without using the SQL, matched all 14 amount columns on 20 random data sets (6,000 invoices, 1,854 daily rows).
- The rule above held on every row of the random data.

These tests used made-up data on MySQL 8.0.

## How it differs from the daily tracker

My [loan collection tracker](https://github.com/amitavbiswas/loan-collection-tracker-sql) shows each day's workload: what is due, missed and overdue today. This report shows what happened to each due date's money afterwards. Both use the same rules for due dates, collection days and late fees.

## Files

| File | What it is |
|---|---|
| [collection_dpd_bucket.sql](collection_dpd_bucket.sql) | The query |
| [COLUMNS.md](COLUMNS.md) | All 23 output columns |
| [sample/sample_data.sql](sample/sample_data.sql) | Made-up data and expected results |

## Note on data

Table and column names are generalised. This repository holds no raw production data. The screenshots show daily totals from the live report.

---

<div align="center">

<b>Amitav Biswas</b> · Senior Data &amp; BI Analyst · Dhaka, Bangladesh

<a href="https://amitavbiswas.github.io">Portfolio</a> &nbsp;·&nbsp; <a href="https://amitavbiswas.github.io/work/collection-tracker.html">Case study</a> &nbsp;·&nbsp; <a href="https://www.linkedin.com/in/amitavbiswas/">LinkedIn</a> &nbsp;·&nbsp; <a href="https://github.com/amitavbiswas">More projects</a>

</div>
