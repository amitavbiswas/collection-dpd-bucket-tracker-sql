# Output columns

One row per calendar day. All amounts are in taka. Columns are in the order the SQL returns them.

"Due that day" means invoices whose due date is the row's date. Percentages are empty on days with nothing due.

| # | Column | Meaning |
|---|---|---|
| 1 | `Date` | The due date, and also the day cash arrived for columns 20 to 22 |
| 2 | `Proj Amnt` | Still owed at the start of the due date |
| 3 | `Early Paid Amnt` | Paid before the due date |
| 4 | `P_Amnt` | Total due that day: `Proj Amnt` + `Early Paid Amnt` |
| 5 | `On Time Amnt` | Paid on the due date |
| 6 | `0 DPD Amnt` | Not late: `Early Paid Amnt` + `On Time Amnt` |
| 7 | `0 DPD Amnt %` | `0 DPD Amnt` as a share of `P_Amnt` |
| 8 | `DPD 1-3 Amnt` | Collected 1 to 3 days late |
| 9 | `DPD 1-3 Amnt %` | Share of `P_Amnt` |
| 10 | `DPD 4-6 Amnt` | Collected 4 to 6 days late |
| 11 | `DPD 4-6 Amnt %` | Share of `P_Amnt` |
| 12 | `DPD 7-9 Amnt` | Collected 7 to 9 days late |
| 13 | `DPD 7-9 Amnt %` | Share of `P_Amnt` |
| 14 | `DPD 10+ Amnt` | Collected 10 or more days late |
| 15 | `DPD 10+ Amnt %` | Share of `P_Amnt` |
| 16 | `P_Coltd_Amnt` | Collected so far for this due date, on time or late |
| 17 | `Total Collection %` | `P_Coltd_Amnt` as a share of `P_Amnt` |
| 18 | `Still Pend Amnt` | Not collected yet for this due date |
| 19 | `Pend Amnt %` | Share of `P_Amnt` |
| 20 | `T_Coltd_Amnt_This_D` | Principal received on this calendar day, for any due date |
| 21 | `T_Coltd_This_D vs P_Amnt %` | Column 20 as a share of `P_Amnt`. Can be above 100% |
| 22 | `T_M_In_This_D` | Principal and late fees received on this calendar day |
| 23 | `Overdue Total Outstanding` | All overdue principal and pending late fees on this day. Invoices due today are not included |

Columns 2 to 19 count cash and discounts. Columns 20 to 22 count cash only.
