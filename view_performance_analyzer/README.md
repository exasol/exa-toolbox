# Exasol View Performance Analyzer

`view_performance_analyzer.sql` checks all view definitions in an Exasol database for SQL patterns that can make queries slow. For every finding it shows the place in the view, the reason and a proposed solution.

It is a single SELECT statement. It reads only the view definitions in the system tables, not your data, and it changes nothing. It checks only the text of the views, not whether a view can be executed. Use `find_broken_views.sql` for that, see [Check that the views work](#check-that-the-views-work). The two files do not depend on each other.

## Why use it

Experience from many upgrades from version 7 to 2025.1.x and higher, and from many migrations to Exasol, shows: views that are kept unchanged usually still work, but a one-time check and a few small changes can make an already very fast database even faster. This is why we developed this tool.

- **Find old workarounds.** If you have used Exasol since version 6 or 7, your views can contain constructs that were recommended at that time to make queries faster, for example ORDER BY FALSE to force a materialization. The optimizer and the query compiler of the releases 2025.1.x and higher are designed for maximum performance. Such a workaround is often no longer needed and can even make queries slower. Test your queries without it and remove it if it does not help anymore.
- **Adapt views from other databases.** Views that were copied 1:1 from Oracle, SQL Server, Teradata or another database may run in Exasol, but this does not mean that they are written in the best way for Exasol.
- **Check your own views.** Views are often written by many people over many years. As long as the result is correct, a slow view often goes unnoticed, but it can slow down every query that uses it.
- **Small effort, lasting benefit.** One SELECT statement checks all views. For every finding it shows the place in the view, the reason and a proposed solution. Every query that uses an improved view can benefit from it.

## Disclaimer

> [!CAUTION]
> **IMPORTANT: THIS TOOL IS ONLY AN AID! EXASOL GIVES NO WARRANTY OF ANY KIND! YOU MUST TEST EVERY CHANGE YOURSELF BEFORE YOU USE IT IN PRODUCTION!**

- **Only an aid:** The tool helps you to find possible performance problems in the views of Exasol releases 2025.1.x and higher. It does nothing more than that. It was written to the best of our knowledge and belief.
- **No warranty and no liability:** Exasol gives no warranty and accepts no liability, neither for the scripts, their results and their recommendations, nor for wrong query results or wrong data caused by changed views or insufficient tests.
- **You must test:** If you change a view or rewrite a query, you must test it thoroughly yourself and check that the results are still correct for your business. Only then use it in production.
- **It may not find everything:** The analyzer covers a very large number of combinations and was tested with them. Even so, it can miss problems, and it can report places that are not a problem (false positives). There is no guarantee that it finds everything or that every finding is a real problem.

## How to run it

1. Open `view_performance_analyzer.sql` in your SQL client. On GitHub, open the file and use the button "Download raw file".
2. Set your SQL client to show all rows. Many clients show only the first rows, DBeaver for example only 200.
3. Run the file as SYS, or as a user with the system privilege SELECT ANY DICTIONARY. It checks all views in the database. In a large database this can take a few minutes.
4. Start with the rows `0 START HERE`, if there are any. At least 3 other views use such a view, so one change can make many queries faster. Then go on with severity 1.
5. Read [Before you change a view](#before-you-change-a-view) before you change anything.

## What the result shows

One row per place: if a view contains the same pattern three times, it gets three rows. The most important rows come first. Every row is only a candidate. Whether a change helps depends on your data and your queries, and only a test can show it.

- **SEVERITY**
  - 0 START HERE: critical, and at least 3 other views use this view
  - 1 CRITICAL: should not be in a view, there are only a few exceptions
  - 2 HIGH: often expensive, often there is a better form
  - 3 CHECK: can be fine, look here if the view is slow
- **VIEW_SCHEMA, VIEW_NAME**: the view
- **USED_IN_VIEWS**: the number of other views that use this view, directly or through other views (up to 16 levels). Within a severity, the views with the highest number come first. The number comes from the view definitions and does not show how often a view is queried
- **FINDING**: the name of the pattern, see the list below
- **PLACE**: for example `2 of 3`, the second of three places with this pattern in the view (at most 1000 are listed)
- **FOUND_TEXT**: the first 120 characters of the view text from this place on, in upper case and shortened:
  - without comments, quotes and special characters in names, and without the schema name in front of columns
  - `''` instead of text literals and constants such as CURRENT_DATE
  - `(...)` instead of subselects in FROM
  - functions only with their first column, for example `NVL(A.X)` instead of `NVL(A.X, 0)`. CASE and IF are shown as CASE with their first column, for example `CASE(A.X)`
- **WHY_IT_IS_SLOW**: why this pattern can be slow
- **SOLUTION**: a proposal, test it with your own data
- **NAME_CHECK**: only filled if the text of the view contains an old name, because the view or its schema was renamed. It shows the correct beginning of the statement up to the view name, for example `CREATE OR REPLACE VIEW "SALES"."ORDERS_NEW"`. Keep everything after the view name, for example a list of columns
- **SCHEMA_CHECK**: only filled if the text of the view contains names without a schema. It shows the correct beginning of the statement, and the schema you must write in front of the tables

SCHEMA_CHECK lists every table once, in upper case and without special characters, and a long list ends with `...`. Own functions (UDFs) without a schema are not listed. Therefore, always read [Before you change a view](#before-you-change-a-view) before you create a view again, even if both columns are empty.

In very long views (more than about 600,000 characters without comments) names, numbers and functions are shortened even more, the tables without a schema are not listed one by one, and USED_IN_VIEWS does not count these views. If only the first part of a view could be checked, the result contains the row VIEW NOT CHECKED COMPLETELY for this view.

## What it looks for

**1 CRITICAL** (0 START HERE, if at least 3 other views use the view)

- ORDER BY: the view or a subselect in it is sorted. If the order was intended, for example for a report, sort in the query of the report instead: a query on the view can return the rows in another order
- ORDER BY FALSE: an old trick that usually makes Exasol store the complete result first
- JOIN WITHOUT EQUALITY: there is no equality like `A.X = B.Y` that is true for every match, for example only a range or an OR, see the examples below

**2 HIGH**

- JOIN ON EXPRESSION: a function or calculation in the join condition, for example `UPPER(A.X) = UPPER(B.X)`
- CORRELATED SUBSELECT: a subselect that returns one value and depends on the current row of the outer query. EXISTS and IN are not reported here
- ANALYTIC FUNCTION: a function with `OVER (...)`, for example ROW_NUMBER
- SELECT DISTINCT: removes duplicate rows
- UNION INSTEAD OF UNION ALL: UNION removes duplicate rows, too
- INTERSECT OR MINUS OR EXCEPT: compares two complete results
- LIMIT OR ROWNUM: limits the number of rows inside the view
- FULL OUTER JOIN: usually joins both tables completely before filters of the query are applied
- IMPORT: loads the external data again in every query that uses the view

**3 CHECK**

- MORE THAN 4 UNION ALL BRANCHES: with 5 or more branches, Exasol usually does not move joins into the branches
- CROSS JOIN: combines every row with every row of the other table, because there is no condition between the tables, subselects or WITH parts, for example `FROM A, B` or `ON 1 = 1`. A normal join like `FROM A, B WHERE A.X = B.Y` is not reported
- JOIN WITH USING: a join written with `USING (X)` instead of `ON A.X = B.X`
- FUNCTION ON FILTER COLUMN: a function or calculation in a filter, for example `WHERE YEAR(ORDER_DATE) = 2026` or `WHERE YEAR_NO * 100 + MONTH_NO = 202601`
- LARGE OR INEXACT DATA TYPE: for example DOUBLE, VARCHAR(2000000) or DECIMAL with more than 18 digits

## Examples: join without equality

Exasol finds the matching rows of a join with an index. This needs a condition like `A.X = B.Y` that is true for every match. Without it, Exasol usually compares every row of one table with every row of the other table.

**OR between two keys**

```sql
-- slow with large tables
SELECT O.ID, C.NAME
FROM ORDERS O
JOIN CUSTOMERS C ON O.CUSTOMER_ID = C.ID OR O.EMAIL = C.EMAIL;

-- often better: one join per key, the second one without the matches of the first
SELECT O.ID, C.NAME
FROM ORDERS O
JOIN CUSTOMERS C ON O.CUSTOMER_ID = C.ID
UNION ALL
SELECT O.ID, C.NAME
FROM ORDERS O
JOIN CUSTOMERS C ON O.EMAIL = C.EMAIL
WHERE O.CUSTOMER_ID <> C.ID OR O.CUSTOMER_ID IS NULL OR C.ID IS NULL;
```

This form is for an inner join. For a LEFT JOIN, put it into a subselect M and write `ORDERS O LEFT JOIN (...) M ON M.ID = O.ID`. O.ID must be unique and never NULL. Test it: for a query that needs only a few orders, the OR can be faster. In EXISTS, write one EXISTS per key and connect them with OR (for NOT EXISTS with AND).

**Only a range** (often the key was simply forgotten, so check the result after the change)

```sql
-- slow with large tables
ON O.ORDER_DATE BETWEEN P.VALID_FROM AND P.VALID_TO

-- better, if both tables have a common key: join on it, too
ON O.PRODUCT_ID = P.PRODUCT_ID
AND O.ORDER_DATE BETWEEN P.VALID_FROM AND P.VALID_TO
```

If there is no common key, for example with a period table, test a table with one row for every day of every period, and join it with `=`. This works for DATE columns. End open periods at the last day you need, not at 9999-12-31.

**The same equality in every OR branch**

```sql
-- slow with large tables
ON (O.CUSTOMER_ID = C.ID AND O.STATUS = 1)
OR (O.CUSTOMER_ID = C.ID AND C.STATUS = 2)

-- better: write the equality once, before the OR
ON O.CUSTOMER_ID = C.ID AND (O.STATUS = 1 OR C.STATUS = 2)
```

**Geo functions:** Exasol can use an index for `ST_CONTAINS(A.GEO, B.GEO)` in the ON of a JOIN, but not in WHERE. Write `A JOIN B ON ST_CONTAINS(A.GEO, B.GEO)`.

## Check that the views work

`find_broken_views.sql` finds views that cannot be executed, for example because a table or a column is missing:

1. Run `find_broken_views.sql` as SYS or as a user with the role DBA. It returns one DESC statement for every view that is outdated, because an object it uses has changed, or that was never compiled.
2. Run all these statements. Let your SQL client continue after errors, and commit afterwards if autocommit is off.
3. Run `find_broken_views.sql` again. A view that is still listed does not work if its DESC statement returns an error. The error message shows the reason. Views with IMPORT can stay in the list although their DESC statement returns no error.

Do this before and after you change a view, because a change can also break other views that use it. Errors in the data, for example a failed type conversion, and revoked privileges appear only when you query the view.

## Before you change a view

> [!CAUTION]
> **IMPORTANT: CHANGE THE VIEW WHERE IT COMES FROM! In many cases, views are not created by hand with a SQL client directly in the Exasol database, but by an ETL tool, a workflow or data warehouse automation tool, or your own scripts and pipelines. If you change such a view only in the database, the next run creates the old version again and overwrites your change. Always change the view at its source, in the tool or in the file that contains its SQL text!**

**Save the old view definition first**, so that you can go back. You find it in the column VIEW_TEXT of SYS.EXA_DBA_VIEWS. Make sure that your SQL client does not cut long texts.

**Then test the new version under a different name**, before you replace the old view. Create it as a second view, for example `CREATE VIEW "SALES"."ORDERS_TEST" AS ...`, and compare the result, the run time and the memory usage (TEMP DB RAM) with the old view. Replace the old view only if the result is still correct and the new version is better. Then drop the test view.

> [!CAUTION]
> **IMPORTANT: THE TEXT OF A VIEW CAN CONTAIN AN OLD NAME! After RENAME VIEW or RENAME SCHEMA the view has a new name, but its text still shows the old name after CREATE VIEW. After RENAME SCHEMA, the old schema name can also be in front of the tables: replace it there, too. If you run the old text, you create a second view or replace a different view, and the slow view stays as it is. Always compare the name after CREATE VIEW with VIEW_SCHEMA and VIEW_NAME first! The analyzer shows the correct name in the column NAME_CHECK.**

```sql
RENAME VIEW SALES.ORDERS_OLD TO ORDERS_NEW;

-- After that, EXA_DBA_VIEWS shows:
-- VIEW_NAME: ORDERS_NEW
-- VIEW_TEXT: CREATE VIEW SALES.ORDERS_OLD AS SELECT ...

-- Correct, if you change the view:
-- CREATE OR REPLACE VIEW "SALES"."ORDERS_NEW" AS SELECT ...
```

> [!CAUTION]
> **IMPORTANT: THE TEXT OF A VIEW CAN CONTAIN NAMES WITHOUT A SCHEMA! If you run this text while a different schema is open, you create the view in the wrong schema, or the view reads the tables of the wrong schema. Always write the schema in front of the view name, all tables and your own functions, but not in front of names that are defined in a WITH part! The analyzer shows the view name and the tables in the column SCHEMA_CHECK.**

> [!CAUTION]
> **IMPORTANT: CREATE OR REPLACE VIEW removes all privileges granted on the view. Users then get the error "insufficient privileges". Always save the privileges before you change a view!**

**1. Before the change: Run this query as SYS or as a user with the role DBA, and keep the complete result. It returns the GRANT statements for all views in the database.**

```sql
SELECT 'GRANT ' || PRIVILEGE || ' ON "' || REPLACE(OBJECT_SCHEMA, '"', '""')
       || '"."' || REPLACE(OBJECT_NAME, '"', '""')
       || '" TO "' || REPLACE(GRANTEE, '"', '""') || '";' AS GRANT_STATEMENT
FROM SYS.EXA_DBA_OBJ_PRIVS
WHERE OBJECT_TYPE = 'VIEW'
ORDER BY 1;
```

**2. After the change: Run the saved GRANT statements of the changed views. Privileges on a complete schema are not affected.**

If you go back to the old definition, use the correct names there, too, and run the GRANT statements again.

## Please also note

- **A finding is a hint, not a proof.** Some patterns are necessary for the correct result. A better form can still be listed, for example a LEFT JOIN with a calculation only on the first table. Test every change with your own data and compare the result, the run time and the memory usage (TEMP DB RAM).
- **A change can make one query faster and another one slower.** Test it with the queries that really use the view, and run each version several times. The first run can be slower, because Exasol creates an index. Run `ALTER SESSION SET QUERY_CACHE = 'OFF';` before the test. Otherwise Exasol can return the stored result of an earlier run, and a slow view looks fast.
- **Write table names in front of the columns.** If an equality in a join has no table names, for example `ON ID = CUSTOMER_ID`, the text does not show which tables it connects. The analyzer then assumes that this equality is fine.
- **Some slow joins are not visible in the view text.** A join between different data types, for example DECIMAL and VARCHAR, or a join on a column that is calculated in a subselect or in another view can be slow as well, but the analyzer does not find it. Look in the [query profile](https://docs.exasol.com/db/latest/performance/profiling.htm) for EXPRESSION INDEX, or for a large table that is read completely (SCAN) although only a few of its rows are needed.

More background: [Best practices in the Exasol documentation](https://docs.exasol.com/db/latest/performance/best_practices.htm)

<sub>You can use the scripts as they are. They are open source (MIT license), so you can also adapt them to your needs. They were developed and tested with the help of AI (Claude Code). An Exasol Solution Engineer defined all requirements, provided the input, reviewed the results and carried out additional tests. The texts and severities are easy to change. The regular expressions build on each other, so a small change can add or hide other findings. If you want to change them, we recommend using an AI assistant, too, and comparing the results for all your views before and after the change.</sub>
