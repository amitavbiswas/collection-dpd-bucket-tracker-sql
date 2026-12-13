/* =====================================================================================
   COLLECTION TRACKER WITH DPD BUCKETS                                    MySQL 8
   Author : Amitav Biswas, Senior Data & BI Analyst

   One row = one calendar day. For every due date it answers:
     - How much money was due that day (P_Amnt), and how much was already paid early?
     - How much came in on time (0 DPD), and how much came in late, by delay bucket
       (1-3, 4-6, 7-9, 10+ days past due)?
     - How much is still pending?
     - How much cash actually arrived on that calendar day (principal and late fee)?
     - What is the total overdue outstanding, including late fees still owed?

   Identity that must always hold:
     P_Amnt = 0 DPD + DPD 1-3 + DPD 4-6 + DPD 7-9 + DPD 10+ + Still Pend

   Read-only, one statement, no temp tables. Table and column names are generalised
   for publication.

   Version history
     v2  Speed: disbursements grouped once (was O(n x n)); `limit 100000000` on CTEs that
         MySQL would otherwise merge and recompute (it never removes rows);
         max_execution_time(60000) hint. Output 100% identical.
     v3  Fix: bank-funded invoices with no bank approval timestamp but with money received
         now use the delivery date as the start of credit (they were being dropped).
     v4  Fix: a payment counts on the date of each collection entry (entries between
         00:00 and 01:00 belong to the previous day), not on the invoice's last payment
         date. This matches the operations dashboard (example day: 44 vs 41 invoices).
     v5  Only invoices approved by both the supplier and HQ, the dashboard's first rule.
     v6  Early payments: money paid BEFORE the due date was disappearing from the DPD view.
         P_Amnt now = Proj Amnt (still owed on the due date) + Early Paid Amnt, and
         0 DPD = Early Paid Amnt + On Time Amnt. Proj Amnt and On Time Amnt match the
         daily Collection Tracker report column for column.
   ===================================================================================== */

with

-- STEP 0  Principal per invoice, grouped once (disbursements reference the invoice NUMBER)
task_principal (invoice_number, principal) as (
    select
        disbursements.invoice_ref,
        sum(disbursements.invoice_amount)
    from disbursements
    where disbursements.deleted_at is null
    group by disbursements.invoice_ref
),

-- STEP 1  Due date, amount to collect, and order value per invoice.
--         Due date = start of credit + credit days. Start of credit = bank approval for
--         bank-funded invoices (or delivery date if approval is missing but money arrived),
--         delivery date for all others.
invoice_due (invoice_id, repayment_status, due_date, due_amount, order_value) as (
    select
        invoices.id,
        coalesce(invoices.repayment_status, 'null'),
        date_add(
            case when invoices.funding_source = 'BANK_FUNDED'
                then coalesce(date(invoices.bank_approved_at),
                    case when invoices.last_payment_date is not null
                        or coalesce(invoices.total_collected_amount, 0) > 0
                        then date(invoices.delivery_date) end)
                else date(invoices.delivery_date) end,
            interval coalesce(invoices.credit_tenure_days, 0) day),
        coalesce(invoices.collectible_amount, 0),
        coalesce(task_principal.principal, 0)
    from invoices
    left join task_principal on task_principal.invoice_number = invoices.invoice_number
    where invoices.deleted_at is null
        and invoices.is_supplier_approved = 1 -- v5: approved by the supplier
        and invoices.is_hq_approved = 1 -- v5: and by HQ
        and case when invoices.funding_source = 'BANK_FUNDED'
            then coalesce(date(invoices.bank_approved_at),
                case when invoices.last_payment_date is not null
                    or coalesce(invoices.total_collected_amount, 0) > 0
                    then date(invoices.delivery_date) end)
            else date(invoices.delivery_date) end is not null
    limit 100000000
),

-- STEP 2  Every collection entry, dated by its own timestamp.
--         Entries between 00:00 and 01:00 count for the previous day (the 1 AM rule).
collection_rows (collection_day, invoice_id, collected_amount, paid_amount, due_date, due_amount) as (
    select
        case when hour(collections.collected_at) < 1
            then date(date_sub(collections.collected_at, interval 1 day))
            else date(collections.collected_at) end,
        collections.invoice_id,
        coalesce(collections.collected_amount, 0),
        coalesce(collections.collected_amount, 0) + coalesce(collections.discount_amount, 0),
        invoice_due.due_date,
        invoice_due.due_amount
    from collections
    join invoice_due on invoice_due.invoice_id = collections.invoice_id
    where collections.deleted_at is null
    limit 100000000
),

-- STEP 3  Cash per invoice per day, and the cash received before that day (running sum)
collection_daily (collection_day, invoice_id, due_date, due_amount, day_cash, cash_before) as (
    select
        collection_rows.collection_day, collection_rows.invoice_id,
        collection_rows.due_date, collection_rows.due_amount,
        sum(collection_rows.collected_amount),
        sum(sum(collection_rows.collected_amount)) over (partition by collection_rows.invoice_id order by collection_rows.collection_day)
            - sum(collection_rows.collected_amount)
    from collection_rows
    group by collection_rows.collection_day, collection_rows.invoice_id, collection_rows.due_date, collection_rows.due_amount
),

-- STEP 4  Split each day's cash three ways: principal (up to what is still owed),
--         late fee (0.3% of the due amount per day late), and anything beyond that
--         (duplicate or extra entries)
collection_split (collection_day, invoice_id, due_date, main_cash, late_fine, extra_entry) as (
    select
        collection_daily.collection_day, collection_daily.invoice_id, collection_daily.due_date,
        greatest(least(collection_daily.day_cash, collection_daily.due_amount - collection_daily.cash_before), 0),
        least(collection_daily.day_cash
                - greatest(least(collection_daily.day_cash, collection_daily.due_amount - collection_daily.cash_before), 0),
            collection_daily.due_amount * 0.003
                * greatest(datediff(collection_daily.collection_day, collection_daily.due_date), 0)),
        collection_daily.day_cash
            - greatest(least(collection_daily.day_cash, collection_daily.due_amount - collection_daily.cash_before), 0)
            - least(collection_daily.day_cash
                    - greatest(least(collection_daily.day_cash,
                        collection_daily.due_amount - collection_daily.cash_before),
                        0),
                collection_daily.due_amount * 0.003
                    * greatest(datediff(collection_daily.collection_day, collection_daily.due_date), 0))
    from collection_daily
    limit 100000000
),

-- STEP 5  Per invoice: paid before the due date, paid by the due date, paid in total
invoice_payments (invoice_id, repayment_status, due_date, due_amount, order_value, paid_early, paid_by_due, paid_total) as (
    select
        invoice_due.invoice_id, invoice_due.repayment_status, invoice_due.due_date,
        invoice_due.due_amount, invoice_due.order_value,
        coalesce(sum(case
            when collection_rows.collection_day < invoice_due.due_date then collection_rows.paid_amount
        end),
            0),
        coalesce(sum(case
            when collection_rows.collection_day <= invoice_due.due_date then collection_rows.paid_amount
        end),
            0),
        coalesce(sum(collection_rows.paid_amount), 0)
    from invoice_due
    left join collection_rows on collection_rows.invoice_id = invoice_due.invoice_id
    group by invoice_due.invoice_id, invoice_due.repayment_status, invoice_due.due_date, invoice_due.due_amount,
        invoice_due.order_value
),

-- STEP 6  Still owed at the start of the due date, paid on the due date,
--         written off (closed but unpaid), and paid early (capped at the due amount)
invoice_stage (invoice_id, due_date, due_amount, order_value, remaining_at_start, paid_on_due, written_off, early_paid) as (
    select
        invoice_payments.invoice_id, invoice_payments.due_date, invoice_payments.due_amount, invoice_payments.order_value,
        case when invoice_payments.due_amount - invoice_payments.paid_early < 1 then 0
            else invoice_payments.due_amount - invoice_payments.paid_early end,
        greatest(invoice_payments.paid_by_due - invoice_payments.paid_early, 0),
        case when invoice_payments.repayment_status = 'closed'
            and invoice_payments.due_amount - invoice_payments.paid_total >= 1 then 1 else 0 end,
        least(invoice_payments.paid_early, invoice_payments.due_amount) -- v6
    from invoice_payments
    limit 100000000
),

-- STEP 7  projected = on time + missed. 1 taka tolerance; written-off invoices are not
--         counted as missed
invoice_summary (invoice_id, due_date, due_amount, order_value, projected_part, ontime_part, missed, early_part) as (
    select
        invoice_stage.invoice_id, invoice_stage.due_date, invoice_stage.due_amount, invoice_stage.order_value,
        least(invoice_stage.paid_on_due, invoice_stage.remaining_at_start)
            + case when invoice_stage.written_off = 1 then 0
                when invoice_stage.remaining_at_start - least(invoice_stage.paid_on_due,
                    invoice_stage.remaining_at_start) < 1
                then 0
                else invoice_stage.remaining_at_start - least(invoice_stage.paid_on_due,
                    invoice_stage.remaining_at_start)
            end,
        least(invoice_stage.paid_on_due, invoice_stage.remaining_at_start),
        case when invoice_stage.written_off = 1 then 0
            when invoice_stage.remaining_at_start - least(invoice_stage.paid_on_due,
                invoice_stage.remaining_at_start) < 1
            then 0
            else invoice_stage.remaining_at_start - least(invoice_stage.paid_on_due, invoice_stage.remaining_at_start) end,
        invoice_stage.early_paid
    from invoice_stage
    limit 100000000
),

-- STEP 8  Payments after the due date, per day, with the amount paid late before that day
late_payments (invoice_id, due_date, collection_day, missed, day_paid, paid_before) as (
    select
        collection_rows.invoice_id, collection_rows.due_date, collection_rows.collection_day,
        invoice_summary.missed,
        sum(collection_rows.paid_amount),
        sum(sum(collection_rows.paid_amount)) over (partition by collection_rows.invoice_id order by collection_rows.collection_day)
            - sum(collection_rows.paid_amount)
    from collection_rows
    join invoice_summary on invoice_summary.invoice_id = collection_rows.invoice_id
    where collection_rows.collection_day > collection_rows.due_date
    group by collection_rows.invoice_id, collection_rows.due_date, collection_rows.collection_day, invoice_summary.missed
),

-- STEP 9  Each late payment: days past due (DPD), amount recovered (capped at what was
--         missed), and whether this payment cleared the invoice
bucket_rows (invoice_id, due_date, dpd, recovered, cleared) as (
    select
        late_payments.invoice_id,
        late_payments.due_date,
        datediff(late_payments.collection_day, late_payments.due_date),
        least(late_payments.day_paid, greatest(late_payments.missed - late_payments.paid_before, 0)),
        case when late_payments.missed - late_payments.paid_before >= 1
            and late_payments.missed - late_payments.paid_before - late_payments.day_paid < 1 then 1 else 0 end
    from late_payments
    limit 100000000
),

-- STEP 10 Per invoice: the DPD on which it cleared, and money recovered in each bucket
invoice_recovery (invoice_id, clear_dpd, recovered_total, recovered_0_3, recovered_4_6, recovered_7_9,
    recovered_10_plus) as (
        select
            bucket_rows.invoice_id,
            min(case when bucket_rows.cleared = 1 then bucket_rows.dpd end),
            sum(bucket_rows.recovered),
            sum(case when bucket_rows.dpd between 0 and 3 then bucket_rows.recovered else 0 end),
            sum(case when bucket_rows.dpd between 4 and 6 then bucket_rows.recovered else 0 end),
            sum(case when bucket_rows.dpd between 7 and 9 then bucket_rows.recovered else 0 end),
            sum(case when bucket_rows.dpd >= 10 then bucket_rows.recovered else 0 end)
        from bucket_rows
        group by bucket_rows.invoice_id
    ),

-- STEP 11 Join each projected invoice to its recovery
invoice_bucket (invoice_id, due_date, due_amount, order_value, projected_part, ontime_part, missed, early_part,
    clear_dpd, recovered_total, recovered_0_3, recovered_4_6, recovered_7_9, recovered_10_plus) as (
        select
            invoice_summary.invoice_id, invoice_summary.due_date, invoice_summary.due_amount, invoice_summary.order_value,
            invoice_summary.projected_part, invoice_summary.ontime_part, invoice_summary.missed, invoice_summary.early_part,
            invoice_recovery.clear_dpd,
            coalesce(invoice_recovery.recovered_total, 0),
            coalesce(invoice_recovery.recovered_0_3, 0),
            coalesce(invoice_recovery.recovered_4_6, 0),
            coalesce(invoice_recovery.recovered_7_9, 0),
            coalesce(invoice_recovery.recovered_10_plus, 0)
        from invoice_summary
        left join invoice_recovery on invoice_recovery.invoice_id = invoice_summary.invoice_id
        limit 100000000
    ),

-- STEP 12 Bucket summary per due date
bucket_summary (report_day, projected_invoice, projected_order_value, projected_amount,
    ontime_invoice, ontime_amount, early_amount, due_day_amount, due_day_ontime_amount,
    bucket_0_3_invoice, bucket_0_3_amount,
    bucket_4_6_invoice, bucket_4_6_amount,
    bucket_7_9_invoice, bucket_7_9_amount,
    bucket_10_plus_invoice, bucket_10_plus_amount,
    recovered_amount, pending_invoice, pending_amount) as (
        select
            invoice_bucket.due_date,
            count(case when invoice_bucket.projected_part + invoice_bucket.early_part > 0 then 1 end),
            sum(case
                when invoice_bucket.projected_part + invoice_bucket.early_part > 0 then invoice_bucket.order_value
                else 0
            end),
            sum(invoice_bucket.projected_part + invoice_bucket.early_part),
            -- v6: P_Amnt = still owed on the due date + paid early
            count(case
                when invoice_bucket.projected_part + invoice_bucket.early_part > 0 and invoice_bucket.missed = 0 then 1
            end),
            sum(invoice_bucket.ontime_part + invoice_bucket.early_part), -- v6: 0 DPD = paid early + paid on the due date
            sum(invoice_bucket.early_part),
            sum(invoice_bucket.projected_part), -- v6: still owed on the due date (Proj Amnt)
            sum(invoice_bucket.ontime_part), -- v6: paid on the due date (On Time Amnt)
            count(case when invoice_bucket.missed > 0 and invoice_bucket.clear_dpd between 0 and 3 then 1 end),
            sum(invoice_bucket.recovered_0_3),
            count(case when invoice_bucket.missed > 0 and invoice_bucket.clear_dpd between 4 and 6 then 1 end),
            sum(invoice_bucket.recovered_4_6),
            count(case when invoice_bucket.missed > 0 and invoice_bucket.clear_dpd between 7 and 9 then 1 end),
            sum(invoice_bucket.recovered_7_9),
            count(case when invoice_bucket.missed > 0 and invoice_bucket.clear_dpd >= 10 then 1 end),
            sum(invoice_bucket.recovered_10_plus),
            sum(invoice_bucket.recovered_total),
            count(case when invoice_bucket.missed > 0 and invoice_bucket.clear_dpd is null then 1 end),
            sum(greatest(invoice_bucket.missed - invoice_bucket.recovered_total, 0))
        from invoice_bucket
        where invoice_bucket.due_date <= curdate()
        group by invoice_bucket.due_date
    ),

-- STEP 13 Cash that actually arrived on each calendar day
collection_side (report_day, day_collected_invoice, day_collected_amount, day_late_fine, day_extra_entry) as (
    select
        collection_split.collection_day,
        count(distinct collection_split.invoice_id),
        sum(collection_split.main_cash),
        sum(collection_split.late_fine),
        sum(collection_split.extra_entry)
    from collection_split
    group by collection_split.collection_day
),

-- STEP 14 Report spine: every due date and every collection date
report_days (report_day) as (
    select bucket_summary.report_day from bucket_summary
    union
    select collection_side.report_day from collection_side
),

-- =====================================================================================
-- OVERDUE BLOCK: the same logic as the daily Collection Tracker, limited to what is
-- needed for `Overdue Total Outstanding`
-- =====================================================================================

-- STEP 15 What entered the overdue book on each due date:
--         missed amount, the full due amount of missed invoices (the late-fee base),
--         and that base weighted by its due date (amount x to_days(due_date))
overdue_due_side (report_day, missed_amount, missed_order_amount, missed_fee_days) as (
    select
        invoice_summary.due_date,
        sum(invoice_summary.missed),
        sum(case when invoice_summary.missed > 0
            then invoice_summary.due_amount else 0 end),
        sum(case when invoice_summary.missed > 0
            then invoice_summary.due_amount * to_days(invoice_summary.due_date) else 0 end)
    from invoice_summary
    where invoice_summary.due_date <= curdate()
    group by invoice_summary.due_date
),

-- STEP 16 First late payment day per overdue invoice. From that day the invoice stops
--         accruing a pending late fee (the dashboard's rule)
overdue_first_late_pay (invoice_id, due_date, due_amount, first_pay_day) as (
    select
        late_payments.invoice_id,
        late_payments.due_date,
        invoice_summary.due_amount,
        min(late_payments.collection_day)
    from late_payments
    join invoice_summary on invoice_summary.invoice_id = late_payments.invoice_id
    where late_payments.missed > 0
    group by late_payments.invoice_id, late_payments.due_date, invoice_summary.due_amount
),

-- STEP 17 Late-fee base and day weight that leave the book on each first-payment day
overdue_fee_drop (report_day, fee_drop_amount, fee_drop_days) as (
    select
        overdue_first_late_pay.first_pay_day,
        sum(overdue_first_late_pay.due_amount),
        sum(overdue_first_late_pay.due_amount * to_days(overdue_first_late_pay.due_date))
    from overdue_first_late_pay
    group by overdue_first_late_pay.first_pay_day
),

-- STEP 18 Overdue money recovered on each collection day, capped at what is still owed,
--         so overpayment never makes the overdue balance negative
overdue_recovery (report_day, recovered_amount) as (
    select
        late_payments.collection_day,
        sum(least(late_payments.day_paid,
            greatest(late_payments.missed - late_payments.paid_before, 0)))
    from late_payments
    group by late_payments.collection_day
),

-- STEP 19 Daily inflow and outflow of the overdue book in one table
overdue_daily (report_date, missed_amount, missed_order_amount, missed_fee_days,
    recovered_amount, fee_drop_amount, fee_drop_days) as (
        select
            report_days.report_day,
            coalesce(overdue_due_side.missed_amount, 0),
            coalesce(overdue_due_side.missed_order_amount, 0),
            coalesce(overdue_due_side.missed_fee_days, 0),
            coalesce(overdue_recovery.recovered_amount, 0),
            coalesce(overdue_fee_drop.fee_drop_amount, 0),
            coalesce(overdue_fee_drop.fee_drop_days, 0)
        from report_days
        left join overdue_due_side on overdue_due_side.report_day = report_days.report_day
        left join overdue_recovery on overdue_recovery.report_day = report_days.report_day
        left join overdue_fee_drop on overdue_fee_drop.report_day = report_days.report_day
        limit 100000000
    ),

-- STEP 20 Running balance = cumulative (in - out) minus today's own inflow,
--         so an invoice that falls due TODAY is not overdue today
overdue_running (report_date, overdue_outstanding, overdue_fee_base, overdue_fee_days) as (
    select
        overdue_daily.report_date,
        sum(overdue_daily.missed_amount - overdue_daily.recovered_amount)
            over (order by overdue_daily.report_date) - overdue_daily.missed_amount,
        sum(overdue_daily.missed_order_amount - overdue_daily.fee_drop_amount)
            over (order by overdue_daily.report_date) - overdue_daily.missed_order_amount,
        sum(overdue_daily.missed_fee_days - overdue_daily.fee_drop_days)
            over (order by overdue_daily.report_date) - overdue_daily.missed_fee_days
    from overdue_daily
    limit 100000000
),

-- STEP 21 Overdue Total Outstanding = overdue principal + pending late fee.
--         Late fee in closed form: 0.3% x (base x to_days(today) - sum of amount x to_days(due date))
overdue_total (report_date, overdue_total_outstanding) as (
    select
        overdue_running.report_date,
        round(overdue_running.overdue_outstanding
                + round(0.003 * (overdue_running.overdue_fee_base * to_days(overdue_running.report_date)
                        - overdue_running.overdue_fee_days), 2), 2)
    from overdue_running
    limit 100000000
)

-- STEP 22 Final output: 23 columns, one row per day
select /*+ max_execution_time(60000) */
    report_days.report_day as `Date`,
    coalesce(bucket_summary.due_day_amount, 0) as `Proj Amnt`, -- still owed on the due date
    coalesce(bucket_summary.early_amount, 0) as `Early Paid Amnt`, -- paid before the due date
    coalesce(bucket_summary.projected_amount, 0) as `P_Amnt`, -- total due that day (Proj + Early)
    coalesce(bucket_summary.due_day_ontime_amount, 0) as `On Time Amnt`, -- paid on the due date
    coalesce(bucket_summary.ontime_amount, 0) as `0 DPD Amnt`, -- Early + On Time
    round(coalesce(bucket_summary.ontime_amount, 0) * 100
            / nullif(bucket_summary.projected_amount, 0), 2) as `0 DPD Amnt %`,
    coalesce(bucket_summary.bucket_0_3_amount, 0) as `DPD 1-3 Amnt`,
    round(coalesce(bucket_summary.bucket_0_3_amount, 0) * 100
            / nullif(bucket_summary.projected_amount, 0), 2) as `DPD 1-3 Amnt %`,
    coalesce(bucket_summary.bucket_4_6_amount, 0) as `DPD 4-6 Amnt`,
    round(coalesce(bucket_summary.bucket_4_6_amount, 0) * 100
            / nullif(bucket_summary.projected_amount, 0), 2) as `DPD 4-6 Amnt %`,
    coalesce(bucket_summary.bucket_7_9_amount, 0) as `DPD 7-9 Amnt`,
    round(coalesce(bucket_summary.bucket_7_9_amount, 0) * 100
            / nullif(bucket_summary.projected_amount, 0), 2) as `DPD 7-9 Amnt %`,
    coalesce(bucket_summary.bucket_10_plus_amount, 0) as `DPD 10+ Amnt`,
    round(coalesce(bucket_summary.bucket_10_plus_amount, 0) * 100
            / nullif(bucket_summary.projected_amount, 0), 2) as `DPD 10+ Amnt %`,
    coalesce(bucket_summary.ontime_amount, 0)
        + coalesce(bucket_summary.recovered_amount, 0) as `P_Coltd_Amnt`,
    round((coalesce(bucket_summary.ontime_amount, 0) + coalesce(bucket_summary.recovered_amount, 0)) * 100
            / nullif(bucket_summary.projected_amount, 0), 2) as `Total Collection %`,
    coalesce(bucket_summary.pending_amount, 0) as `Still Pend Amnt`,
    round(coalesce(bucket_summary.pending_amount, 0) * 100
            / nullif(bucket_summary.projected_amount, 0), 2) as `Pend Amnt %`,
    coalesce(collection_side.day_collected_amount, 0) as `T_Coltd_Amnt_This_D`,
    round(coalesce(collection_side.day_collected_amount, 0) * 100
            / nullif(bucket_summary.projected_amount, 0), 2) as `T_Coltd_This_D vs P_Amnt %`,
    coalesce(collection_side.day_collected_amount, 0)
        + coalesce(collection_side.day_late_fine, 0) as `T_M_In_This_D`,
    coalesce(overdue_total.overdue_total_outstanding, 0) as `Overdue Total Outstanding`
from report_days
left join bucket_summary on bucket_summary.report_day = report_days.report_day
left join collection_side on collection_side.report_day = report_days.report_day
left join overdue_total on overdue_total.report_date = report_days.report_day
order by report_days.report_day asc;
