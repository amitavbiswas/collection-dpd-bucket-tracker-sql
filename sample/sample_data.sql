/* =====================================================================================
   SAMPLE DATA for collection_dpd_bucket.sql                                    MySQL 8
   Everything here is made up. Each due date holds one invoice of 10,000 that shows one
   situation. Dates are relative to today, so the results are the same on any day.

   Run this file first, then collection_dpd_bucket.sql in the same database.
   ===================================================================================== */

create database if not exists dpd_tracker_demo;
use dpd_tracker_demo;

drop table if exists collections, disbursements, invoices, sample_expected;

-- the three tables the query reads ----------------------------------------------------

create table invoices (
    id                      int primary key,
    invoice_number          varchar(20) not null unique,
    repayment_status        varchar(20) null,            -- 'closed' with money unpaid = written off
    funding_source          varchar(20) not null,        -- 'BANK_FUNDED' or 'OWN'
    bank_approved_at        datetime null,               -- credit starts here if bank funded
    delivery_date           datetime null,               -- credit starts here otherwise
    credit_tenure_days      int null,
    collectible_amount      decimal(14, 2) null,
    total_collected_amount  decimal(14, 2) null,
    last_payment_date       datetime null,
    is_supplier_approved    tinyint not null,
    is_hq_approved          tinyint not null,
    deleted_at              datetime null
);

create table disbursements (
    id              int auto_increment primary key,
    invoice_ref     varchar(20) not null,                -- holds the invoice NUMBER, not the id
    invoice_amount  decimal(14, 2) not null,
    deleted_at      datetime null,
    key (invoice_ref)
);

create table collections (
    id                int auto_increment primary key,
    invoice_id        int not null,                      -- holds invoices.id
    collected_at      datetime not null,
    collected_amount  decimal(14, 2) null,
    discount_amount   decimal(14, 2) null,
    deleted_at        datetime null,
    key (invoice_id)
);

-- what each due date should show ------------------------------------------------------

create table sample_expected (
    invoice_id    int primary key,
    days_ago      int not null,                          -- due date = today minus this
    situation     varchar(100) not null,
    p_amnt        decimal(14, 2) null,                   -- null = must not appear as due money
    early_paid    decimal(14, 2) null,
    on_time       decimal(14, 2) null,
    dpd_1_3       decimal(14, 2) null,
    dpd_4_6       decimal(14, 2) null,
    dpd_7_9       decimal(14, 2) null,
    dpd_10_plus   decimal(14, 2) null,
    still_pend    decimal(14, 2) null
);

insert into sample_expected values
    (1,  50, 'paid on the due date',                                  10000,  0,     10000, 0,     0,     0,     0,     0),
    (2,  47, 'paid 2 days early',                                     10000,  10000, 0,     0,     0,     0,     0,     0),
    (3,  44, 'paid 2 days late, with the late fee',                   10000,  0,     0,     10000, 0,     0,     0,     0),
    (4,  41, 'paid 5 days late',                                      10000,  0,     0,     0,     10000, 0,     0,     0),
    (5,  38, 'paid 8 days late',                                      10000,  0,     0,     0,     0,     10000, 0,     0),
    (6,  35, 'paid 12 days late',                                     10000,  0,     0,     0,     0,     0,     10000, 0),
    (7,  32, 'never paid',                                            10000,  0,     0,     0,     0,     0,     0,     10000),
    (8,  29, '2,000 early, 3,000 on time, 1,000 + 1,500 late, rest unpaid', 10000, 2000, 3000, 1000, 1500, 0,   0,     2500),
    (9,  25, 'paid at 00:30 the next morning: still on time',         10000,  0,     10000, 0,     0,     0,     0,     0),
    (10, 21, 'written off: closed with nothing paid',                 0,      0,     0,     0,     0,     0,     0,     0),
    (11, 18, 'paid with 0.50 missing: counts as fully paid',          9999.5, 0,     9999.5, 0,    0,     0,     0,     0),
    (12, 15, 'the same payment entered twice',                        10000,  0,     10000, 0,     0,     0,     0,     0),
    (13, 12, 'bank funded, approval time missing, money received',    10000,  0,     10000, 0,     0,     0,     0,     0),
    (14, 9,  '9,500 cash and 500 discount',                           10000,  0,     10000, 0,     0,     0,     0,     0),
    (15, 6,  'not approved by head office',                           null,   null,  null,  null,  null,  null,  null,  null),
    (16, 0,  'due today, not paid yet: pending but not overdue',      10000,  0,     0,     0,     0,     0,     0,     10000),
    (17, -5, 'due in 5 days',                                         null,   null,  null,  null,  null,  null,  null,  null);

-- invoices: 10 days of credit, so delivery is 10 days before the due date --------------

insert into invoices
select
    sample_expected.invoice_id,
    concat('INV-', lpad(sample_expected.invoice_id, 4, '0')),
    case when sample_expected.invoice_id = 10 then 'closed' else 'open' end,
    case when sample_expected.invoice_id in (2, 4, 13) then 'BANK_FUNDED' else 'OWN' end,
    case when sample_expected.invoice_id in (2, 4)
         then date_sub(curdate(), interval sample_expected.days_ago + 10 day) end,
    date_sub(curdate(), interval sample_expected.days_ago + 10 day),
    10,
    10000,
    case when sample_expected.invoice_id = 13 then 10000 else 0 end,
    null,
    1,
    case when sample_expected.invoice_id = 15 then 0 else 1 end,
    null
from sample_expected;

insert into disbursements (invoice_ref, invoice_amount)
select invoices.invoice_number, 9500
from invoices;

-- payments: (invoice, days after the due date, time of day, cash, discount) -----------

insert into collections (invoice_id, collected_at, collected_amount, discount_amount)
select
    payment_plan.invoice_id,
    addtime(
        timestamp(date_sub(curdate(), interval sample_expected.days_ago - payment_plan.days_after_due day)),
        payment_plan.paid_time),
    payment_plan.cash,
    payment_plan.discount
from sample_expected
join (
    select 1 as invoice_id, 0 as days_after_due, '12:00:00' as paid_time, 10000.00 as cash, 0.00 as discount
    union all select 2,  -2, '12:00:00', 10000,  0
    union all select 3,  2,  '12:00:00', 10060,  0       -- 10,000 + late fee of 0.3% x 2 days
    union all select 4,  5,  '12:00:00', 10150,  0       -- 10,000 + late fee of 0.3% x 5 days
    union all select 5,  8,  '12:00:00', 10000,  0
    union all select 6,  12, '12:00:00', 10000,  0
    union all select 8,  -1, '12:00:00', 2000,   0
    union all select 8,  0,  '12:00:00', 3000,   0
    union all select 8,  3,  '12:00:00', 1000,   0
    union all select 8,  6,  '12:00:00', 1500,   0
    union all select 9,  1,  '00:30:00', 10000,  0
    union all select 11, 0,  '12:00:00', 9999.5, 0
    union all select 12, 0,  '12:00:00', 10000,  0
    union all select 12, 0,  '12:05:00', 10000,  0
    union all select 13, 0,  '12:00:00', 10000,  0
    union all select 14, 0,  '12:00:00', 9500,   500
) as payment_plan on payment_plan.invoice_id = sample_expected.invoice_id;
