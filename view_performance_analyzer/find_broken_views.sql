-- =====================================================================
-- Find views that do not work
--
-- DISCLAIMER: This script is only an aid, for Exasol releases 2025.1.x and
-- higher. Exasol gives NO WARRANTY and accepts NO LIABILITY, neither for
-- the script and its results nor for changes you make because of them.
--
-- Exasol marks a view as OUTDATED when an object it uses has changed.
-- This query returns one DESC statement for each of these views and for
-- views that were never compiled.
--
-- 1. Run this query as SYS or as a user with the role DBA.
-- 2. Run all statements it returns. Let the SQL client continue after
--    errors, and commit afterwards if autocommit is off.
-- 3. Run this query again. A view that is still listed does not work if
--    its DESC statement returns an error. The error message shows the
--    reason. Views with IMPORT can stay in the list without an error.
-- =====================================================================
SELECT 'DESC "' || REPLACE(V_SCHEMA, '"', '""') || '"."'
       || REPLACE(V_NAME, '"', '""') || '";' AS DESC_STATEMENT
FROM (
  SELECT V.VIEW_SCHEMA AS V_SCHEMA, V.VIEW_NAME AS V_NAME
  FROM SYS.EXA_DBA_VIEWS V
  LEFT JOIN SYS.EXA_DBA_COLUMNS C
    ON V.VIEW_SCHEMA = C.COLUMN_SCHEMA
    AND V.VIEW_NAME = C.COLUMN_TABLE
  GROUP BY V.VIEW_SCHEMA, V.VIEW_NAME
  HAVING ANY(C.COLUMN_NAME IS NULL)
      OR ANY(C.STATUS = 'OUTDATED')
  UNION ALL
  SELECT COLUMN_SCHEMA, COLUMN_TABLE
  FROM SYS.EXA_SYS_COLUMNS
  WHERE STATUS = 'OUTDATED'
  GROUP BY COLUMN_SCHEMA, COLUMN_TABLE
)
ORDER BY 1;
