-- =====================================================================
-- Exasol View Performance Analyzer
--
-- Finds SQL patterns in view definitions that can make queries slow.
-- Works for all views of a database. Read-only, one SELECT.
-- Run it as SYS or with the system privilege SELECT ANY DICTIONARY, and set
-- your SQL client to show all rows. In a large database it can take a few
-- minutes.
--
-- DISCLAIMER: THIS SCRIPT IS ONLY AN AID. It helps you to find possible
-- performance problems in the views of Exasol releases 2025.1.x and higher.
-- It can miss problems, and it can report places that are not a problem.
-- EXASOL GIVES NO WARRANTY AND ACCEPTS NO LIABILITY, neither for the
-- script, its results and its recommendations, nor for wrong results or
-- data caused by changed views. YOU MUST TEST EVERY CHANGE YOURSELF and
-- check that the results are still correct before you use it in production.
--
-- Result: one row per place, most important first. If a view contains the
-- same pattern three times, it gets three rows.
--   SEVERITY    0 START HERE  critical, and at least 3 other views use this
--                             view: one change can make many queries faster
--               1 CRITICAL    should not be in a view, there are only a few
--                             exceptions
--               2 HIGH        often expensive, often there is a better form
--               3 CHECK       can be fine, look here if the view is slow
--   USED_IN_VIEWS
--               number of other views that use this view, directly or through
--               other views (up to 16 levels). Within a severity, the views
--               with the highest number come first. It does not show how often
--               a view is queried.
--   PLACE       for example 2 of 3, the second of three places in this
--               view. At most 1000 places per view and finding are listed.
--   FOUND_TEXT  the text of the view from this place on, in upper case
--               and shortened: at most 120 characters, without comments and
--               quotes, and without the schema name in front of columns. Text
--               literals and constants such as CURRENT_DATE become empty
--               quotes, subselects in FROM become (...), functions show only
--               their first column.
--   NAME_CHECK, SCHEMA_CHECK
--               only filled if the text of the view contains an old name or
--               names without a schema. They show the correct beginning of the
--               statement up to the view name, and the tables that need a
--               schema. Keep everything after the view name, for example a
--               list of columns. Own functions without a schema are not
--               listed.
--
-- Works for views up to the maximum length of 2000000 characters. In very
-- long views names, numbers and functions in FOUND_TEXT are shortened even
-- more. If only the first part of a view could be checked, there is a row
-- VIEW NOT CHECKED COMPLETELY.
-- Only the text of a view is checked, not whether the view works.
--
-- IMPORTANT before you change a view:
--   If a tool or a script creates the view, change the view there. A change
--   only in the database is lost when the tool or the script runs again.
--   Save the old text (column VIEW_TEXT of EXA_DBA_VIEWS) first. Then create
--   the new version under a different name and compare it with the old view.
--   After RENAME VIEW or RENAME SCHEMA the text of a view still contains
--   the OLD NAME after CREATE VIEW. After RENAME SCHEMA the old schema name
--   can also be in front of the tables. The text can also contain names
--   WITHOUT A SCHEMA. If you run such a text, you can create or replace a
--   different view, or the view reads the tables of a different schema.
--   Always use the names shown in NAME_CHECK and SCHEMA_CHECK.
--   CREATE OR REPLACE VIEW removes all privileges granted on the view. Save
--   them first.
-- =====================================================================
WITH
-- % in a pattern stands for a question mark, because some SQL clients
-- would take a question mark as a parameter.
-- Some patterns work on the reversed text, because a pattern can look
-- ahead, but not back: TCELES is SELECT, MORF is FROM, NIOJ is JOIN,
-- EREHW is WHERE.
-- GROUP BY stores the texts of a step. Without it Exasol calculates them
-- several times as soon as there is a lot of text.
--
-- Step 1: upper case, no comments, empty text literals, single blanks
NO_COMMENTS AS (
  SELECT VIEW_SCHEMA, VIEW_NAME, MAX(SCOPE_SCHEMA) AS SCOPE_SCHEMA,
         MAX(TEXT_NAME) || CASE WHEN LENGTH(MAX(T3)) <= 600000
           OR INSTR(MAX(TEXT_NAME), CHR(1)) = 0 THEN ''
           ELSE CHR(1) END AS TEXT_NAME, MAX(T3) AS TXT
  FROM (
    SELECT VIEW_SCHEMA, VIEW_NAME, SCOPE_SCHEMA,
           -- schema and name after CREATE VIEW as written in the text, CHR(1)
           -- between them (and behind them, if the text is very long)
           LEFT(REGEXP_REPLACE(VIEW_TEXT,
             REPLACE('(%is)^\g<S>CREATE\b\g<S>(%:[O]R\b\g<S>REPLACE\b\g<S>)%(%:[F' ||
             ']ORCE\b\g<S>)%VIEW(%![A-Z0-9_])' ||
             '\g<S>(%:(%:\g<N>\g<S>[.]\g<S>)%(\g<N>)' ||
             '\g<S>[.]\g<S>)%(\g<N>).*+(%(DEFINE)(%<S>(%:[\s\h\x{85}' ||
             '\x{2028}\x{2029}]|[-][-][^\n]*+|[/][*](%:[^*]++|[*]++[^*' ||
             '\x2F])*+[*]++[/])*+)(%<N>"(%:[^"]++|"")*+"|\[[^]]*+\]' ||
             '|[^\s\h\x{85}\x{2028}\x{2029}".,()[\]/-]++))', '%', CHR(63)),
             '\1' || CHR(1) || '\2'), 600) AS TEXT_NAME,
           REGEXP_REPLACE(REGEXP_REPLACE(UPPER(VIEW_TEXT),
             '[\h\x0B-\x0D\x{85}\x{2028}\x{2029}]', ' '), '[^\n -~]', '_')
             AS T1,
           -- a comment becomes the two characters / and *, then a blank.
           -- Names with special characters keep their first four words and
           -- the last one
           '([A-Z0-9_]*+)' AS WORD,
           REGEXP_REPLACE(LOCAL.T1, REPLACE(REPLACE(REPLACE(
             '(%|(")<><><><>(%:[^"]|"")*%([A-Z0-9_]*)' ||
             '(%:[^"A-Z0-9_]|"")*+(")(%!")' ||
             '|(\[)[][][][][^]]*%([A-Z0-9_]*)[^]A-Z0-9_]*+(]))' ||
             '|('')(%:[^'']++|'''')*+''' ||
             '|(/[*])(%:[^*]++|[*]++[^*\/])*+(%:[*]++/|[*]*+\z)' ||
             '|[-][-][^\n]*',
             '<>', LOCAL.WORD || '(%:[^"A-Z0-9_]++|"")*+'),
             '[]', LOCAL.WORD || '[^]A-Z0-9_]*+'),
             '%', CHR(63)), '\1\2\3\4\5\6\7\8\8\9') AS T2,
           -- and no comment of the view at the end
           TRIM(REGEXP_REPLACE(REGEXP_REPLACE(TRANSLATE(REPLACE(LOCAL.T2,
             '/' || '*', ' '), '[]}' || CHR(59), '""  '), '\s+', ' '),
             '\bCOMMENT IS '''' *$', '')) AS T3
    FROM SYS.EXA_DBA_VIEWS)
  GROUP BY VIEW_SCHEMA, VIEW_NAME
),
-- Step 2: names without quotes and schemas. A name that is a keyword gets a
-- quote and an underscore in front, so it is not mistaken for the keyword
PLAIN_NAMES AS (
  SELECT VIEW_SCHEMA, VIEW_NAME, WORDS, MAX(SCOPE_SCHEMA) AS SCOPE_SCHEMA,
         MAX(TEXT_NAME) AS TEXT_NAME, TRIM(MAX(T8)) AS TXT
  FROM (
    SELECT VIEW_SCHEMA, VIEW_NAME, SCOPE_SCHEMA, TEXT_NAME,
           -- the keywords that are needed later
           '(%:[A]LL|AND|ANY|AS|BETWEEN|BIGINT|BY|CASE|CHARACTER|CLOB|CONNECT' ||
           '|CONVERT|CROSS' ||
           '|CURRENT_(%:[C]LUSTER|DATE|SCHEMA|SESSION|STATEMENT|TIMESTAMP' ||
           '|USER)|DATE|DBTIMEZONE|DISTINCT|DOUBLE|ELSE|END|ENDIF|EXCEPT' ||
           '|EXISTS|FALSE|FLOAT|FROM|FULL|GROUP|HAVING|IF|IMPORT|IN|INNER' ||
           '|INTERSECT|IS|JOIN|LEFT|LIKE|LIMIT|LOCALTIMESTAMP|MINUS|NOT' ||
           '|NULL|NUMBER|OBJECT|ON|OR|ORDER|OUTER|OVER|PARTITION|PREFERRING' ||
           '|QUALIFY|REAL' ||
           '|REGEXP_LIKE|RIGHT|ROWNUM|SCOPE_USER|SELECT|SESSIONTIMEZONE|SOME' ||
           '|START|SYSDATE|SYSTIMESTAMP|TABLE|THEN|TIMESTAMP|TRUE|UNION|USER|USING' ||
           '|VALUES|VARCHAR|VARYING|WHEN|WHERE|WINDOW|WITH)' AS WORDS,
           -- no quotes around plain names, no (+), no JDBC brackets, 0.5
           -- instead of .5, and 1e2 instead of 1E2, so that the E is not
           -- taken as a name
           REGEXP_REPLACE(REGEXP_REPLACE(REGEXP_REPLACE(TXT, REPLACE(
             '"(%!' || LOCAL.WORDS || '")([A-Z_][A-Z0-9_]*)"' ||
             '|[(] {0,1}[+] {0,1}[)]|[{]( {0,1}(FN|D|TS|T|OJ)\b){0,1}',
             '%', CHR(63)), ' \1 '),
             REPLACE('(%<![0-9])[.](%=[0-9])', '%', CHR(63)),
             CASE WHEN LENGTH(TXT) <= 600000 THEN ' 0.' ELSE ' ' END),
             REPLACE('(%<![A-Z0-9_".])([0-9]+[.]{0,1}[0-9]*)E(%=[+-]{0,1}[0-9])',
             '%', CHR(63)), '\1e') AS T4,
           REGEXP_REPLACE(REGEXP_REPLACE(LOCAL.T4,
             REPLACE('((%<![.])(%<![.] )\bNOT|[!^]) *=', '%', CHR(63)), '<>'),
             REPLACE(' *([.(),=<>|*+/-]) *| +(%= )', '%', CHR(63)), '\1') AS T5,
           -- a keyword next to a dot is a name, for example in S.USER.X
           REGEXP_REPLACE(LOCAL.T5, REPLACE(
             '\b(' || LOCAL.WORDS || ')(%=[.]["A-Z_*])' ||
             '|(%<=[A-Z_"][.])(' || LOCAL.WORDS || ')\b' ||
             '|(\b[A-Z_][A-Z0-9_]*[0-9][.])(' || LOCAL.WORDS || ')\b',
             '%', CHR(63)), CASE WHEN LENGTH(TXT) <= 600000
             THEN '\3"\1\2\4"' ELSE '\3_' END) AS T6,
           -- an empty literal instead of INTERVAL 1 DAY, EXTRACT(D) instead of
           -- EXTRACT(YEAR FROM D), and T.C instead of S.T.C, but not in
           -- S1.T.C = S2.T.C. Names like UNION_ALL are changed, because the
           -- next steps use these words. Without the word TABLE in FROM TABLE T,
           -- FROM LAST behind NTH_VALUE(...), SYMMETRIC, and the options of
           -- IS JSON. VALUES 1, 2 AS T(X) gets brackets
           REGEXP_REPLACE(REGEXP_REPLACE(LOCAL.T6, REPLACE(
             '\bSYS[.](%=DUAL\b)|\b(UNION|JOIN|ORDER_BY)_(ALL|WHERE|FALSE)\b' ||
             '|\bINTERVAL *('''')( *(YEAR|MONTH|DAY|HOUR|MINUTE|SECOND|TO)\b' ||
             '([(][0-9,]+[)]){0,1})+' ||
             '|(%<=[(])(%:[Y]EAR|MONTH|DAY|HOUR|MINUTE|SECOND' ||
             '|(%:[L]EADING|TRAILING|BOTH)[ '']*) *FROM\b *' ||
             '|(%<![A-Z0-9_".])([A-Z0-9_"]+[.])([A-Z0-9_"]+[.])["A-Z_]' ||
             '(%![^.]*(%<![A-Z0-9_"])\g{-2})[^.]*[.]\g{-1}(*SKIP)(*F)' ||
             '|(%<![A-Z0-9_".])(([A-Z_][A-Z0-9_]*|"[A-Z0-9_]*")[.])+' ||
             '(%=([A-Z_][A-Z0-9_]*|"[A-Z0-9_]*")([.]["A-Z_*]|[(]))' ||
             '|(%<=\bFROM |\bJOIN |,|\bFROM [(]|\bJOIN [(]|,[(])TABLE (%=["A-Z_])' ||
             '|(%<=[)])FROM (%:[F]IRST|LAST)(%=( (RESPECT|IGNORE) NULLS){0,1}' ||
             ' OVER\b)|(%<=\bBETWEEN )A{0,1}SYMMETRIC\b *' ||
             '| FORMAT JSON( ENCODING UTF8){0,1}(%= IS |,)' ||
             '|(%<=\bIS JSON|\bIS NOT JSON)( (VALUE|ARRAY|OBJECT|SCALAR)' ||
             '( WITH(OUT){0,1} UNIQUE( KEYS){0,1}){0,1}' ||
             '| WITH(OUT){0,1} UNIQUE( KEYS){0,1})\b',
             '%', CHR(63)), '\1\2\3'), REPLACE('(%<!")\bVALUES\b(%! *BETWEEN\b)((%:(%!(%<=[0-9'')"]) *' ||
             '(%:[A]S\b|["A-Z_][A-Z0-9_"]*+[(]))(%:[^()]|\g<B>))++)(%= *' ||
             '["A-Z_])(%(DEFINE)(%<B>[(](%:[^()]++|\g<B>)*+[)]))', '%', CHR(63)),
             '(VALUES \1)') AS T7,
           -- in very long views names, numbers and functions are shortened, for
           -- example CUSTOMER to C_MER. The next steps add blanks and markers, the
           -- text can become up to 3 times as long, and Exasol allows 2000000
           CASE WHEN LENGTH(TXT) <= 600000
             THEN REGEXP_REPLACE(LOCAL.T7, '"([A-Z0-9_]*)"', '"_\1"')
             ELSE REGEXP_REPLACE(REGEXP_REPLACE(LOCAL.T7, REPLACE(
               '(%<![A-Z0-9_"])(%!' || LOCAL.WORDS || '\b|EXA_|(%:[E]MITS' ||
               '|ESCAPE|IGNORE|INTO|NULLS|RESPECT|WITHIN)\b)([A-Z_])' ||
               '[A-Z0-9_]{2,}([A-Z0-9_]{3})(%![A-Z0-9_]|[(]' ||
               '(%![A-Z0-9_",]*+[)]AS[(]))' ||
               '|""(*SKIP)(*F)|(")(%:(%=[A-Z0-9_]{1,3}")|[A-Z0-9_]+%)' ||
               '([A-Z0-9_]{0,3}")', '%', CHR(63)),
               '\1\3_\2\4'), REPLACE(
               '\b([WTE])(%:[H]EN|[L]SE)\b' ||
               '|\b([0-9])[0-9]*[.]{0,1}(%:[e][+-]{0,1}[0-9]++){0,1}+' ||
               '(%=' || LOCAL.WORDS || '\b)' ||
               '|\b((%:[C]LOB|DEC|DECIMAL|NUMBER|NUMERIC|N{0,1}VARCHAR2{0,1})' ||
               '[(][0-9]+|(%:[H]ASH[A-Z]*_[A-Z0-9]+|INTO|EMITS)(%=[(])' ||
               '|(%:[A]PPROXIMATE_COUNT_DISTINCT|AVG|CORR|COUNT|COVAR_POP' ||
               '|COVAR_SAMP|EVERY|FIRST_VALUE|GROUP_CONCAT|LAST_VALUE|LISTAGG' ||
               '|MAX|MEDIAN|MIN|MUL|PERCENTILE_(%:[C]ONT|DISC)|REGR_[A-Z0-9]+' ||
               '|ST_[A-Z]+|STDDEV|STDDEV_POP|STDDEV_SAMP|SUM|VARIANCE' ||
               '|VAR_POP|VAR_SAMP)(%=[(])|' || LOCAL.WORDS || '\b)' ||
               '|\b([A-Z_])[A-Z0-9_]*(%=[(](%![A-Z0-9_",]*+[)]AS[(]))' ||
               '|\b([0-9]{1,2})[0-9]*', '%', CHR(63)),
               '\1\2\3\4\5')
             END AS T8
    FROM NO_COMMENTS)
  GROUP BY VIEW_SCHEMA, VIEW_NAME, WORDS
),
-- Step 3: put a marker or blank at every keyword that is needed later
CLEANED AS (
  SELECT VIEW_SCHEMA, VIEW_NAME, MAX(SCOPE_SCHEMA) AS SCOPE_SCHEMA,
         MAX(TEXT_NAME) AS TEXT_NAME, MAX(T13) AS TXT
  FROM (
    SELECT VIEW_SCHEMA, VIEW_NAME, SCOPE_SCHEMA, TEXT_NAME,
           -- The next steps add blanks and markers at keywords, brackets, =
           -- and quotes. If more than 2000000 characters are possible, the
           -- text is cut
           CASE WHEN LENGTH(TXT) > 600000 AND
               3 * LENGTH(TXT) - 2 * NVL(LENGTH(REGEXP_REPLACE(
               TXT, REPLACE('\b[0-9]*[.]{0,1}' || WORDS ||
               '\b|[(=<>]|([)'']|[0-9][.]{0,1})(%=["A-Z_])|[A-Z_](%=")|"(%=[A-Z])',
               '%', CHR(63)), '')), 0)
               > 1999000 THEN LEFT(TXT, 900000) || ' ' || CHR(7)
             ELSE TXT END AS T9,
           -- blank behind keywords, so that only function calls have a name
           -- directly in front of the bracket, and between a number, literal or
           -- name and a keyword, if there is none
           REGEXP_REPLACE(LOCAL.T9, REPLACE(
             '"[A-Z0-9_]*+"(%![A-Z_"])(*SKIP)(*F)' ||
             '|((%:\b|\G)(%:[A]LL|AND|ANY|AS|BETWEEN|BY|DISTINCT|ELSE|EXCEPT' ||
             '|EXISTS|FROM|HAVING|IF|IN|INTERSECT|JOIN|LIKE|LIMIT|MINUS|NOT' ||
             '|ON|OR|QUALIFY|REGEXP_LIKE|SELECT|SOME|THEN|UNION|USING|VALUES' ||
             '|WHEN|WHERE|WITH)(%=[("''*+-])' ||
             '|\b[0-9]++[.]{0,1}(%:[e][+-]{0,1}[0-9]++){0,1}+(%=[A-Z_])' ||
             '|[A-Z0-9_](%=")|"[A-Z0-9_]*+"|''(%=["A-Z_]))', '%', CHR(63)),
             '\1 ') AS T10,
           -- = ANY (SELECT ...) is IN (SELECT ...), LOCAL.K is a column without
           -- a table name
           -- markers: ~ in front of SELECT and FROM, CHR(96) in front of constants
           REGEXP_REPLACE(REGEXP_REPLACE(REGEXP_REPLACE(REPLACE(REPLACE(
             LOCAL.T10, '=ANY (', ' IN ('), '=SOME (', ' IN ('),
             '\bLOCAL[.]', 'LOCAL__'),
             '\b(SELECT|FROM)\b', '~\1'),
             '\b(DATE|TIMESTAMP) *''''', '''''') AS T11,
           REGEXP_REPLACE(LOCAL.T11,
             '\b(CURRENT_(CLUSTER|DATE|SCHEMA|SESSION|STATEMENT|TIMESTAMP|USER)' ||
             '|DBTIMEZONE|FALSE|LOCALTIMESTAMP|NULL|SCOPE_USER|SESSIONTIMEZONE' ||
             '|SYSDATE|SYSTIMESTAMP|TRUE|USER)\b', '`\1') AS T12,
           -- CHR(2) in front of every subselect in a SELECT list, and in
           -- WHERE behind a comma or bracket
           REVERSE(REGEXP_REPLACE(REVERSE(LOCAL.T12), REPLACE(
             '(TCELES~[(])(%:(%=[,(]| *(TCELES|TCNITSID|NI|STSIXE)\b)' ||
             '(%=([^()~]++|([)]([^()]++|\g<-2>)*+[(])|[(])*+(%<=TCELES)~)' ||
             '|(%=[,(])(%![(] *(NI|STSIXE)\b)(%=(%:[^()~ ]++|[ ](%!EREHW\b)' ||
             '|([)]([^()]++|\g<-2>)*+[(])|[(](%!EREHW\b))*+[ (]EREHW\b))',
             '%', CHR(63)), '\1' || CHR(2))) AS T13
    FROM PLAIN_NAMES)
  GROUP BY VIEW_SCHEMA, VIEW_NAME
),
-- Step 4: constants become empty literals, a function call keeps one column
-- in curly brackets. Calls with a subselect stay as they are.
SHORTENED AS (
  SELECT VIEW_SCHEMA, VIEW_NAME, MAX(SCOPE_SCHEMA) AS SCOPE_SCHEMA,
         MAX(TEXT_NAME) AS TEXT_NAME, MAX(TXT) AS TXT, MAX(S11) AS SHORT_TXT
  FROM (
    SELECT VIEW_SCHEMA, VIEW_NAME, SCOPE_SCHEMA, TEXT_NAME, TXT,
           -- CHR(21) in front of a subselect with exactly one row: only
           -- constants, an aggregate without GROUP BY, LIMIT 1 or ROWNUM <= 1
           REGEXP_REPLACE(REGEXP_REPLACE(
             REPLACE(REGEXP_REPLACE(TXT, REPLACE('(\bFROM |\bJOIN |,|\bAS )(%=[(](%:\g<V>|[(]\g<V>[^()]*+\g<B>%[)]' ||
               '|~SELECT (%:[^()L]++|L(%!IMIT 1[)])|\g<B>)*+LIMIT 1[)]' ||
               '|~SELECT (%:[^()~]++|\g<B>)*+~FROM (%:[^()~R]++' ||
               '|R(%!OWNUM(%:<%=1|<2)[)])|\g<B>)*+\bROWNUM(%:<%=1|<2)[)]' ||
               '|~SELECT (%:\g<X>*+' ||
               '(%:~FROM DUAL\b(%: (%:[A]S )%(%!WHERE\b)[A-Z0-9_"]++)%+' ||
               '(%: WHERE \g<X>*+)%+)%+[)]' ||
               '|(%:[^()~A-Z_"]++|"[A-Z0-9_]*+"|(%!\g<G>)' ||
               '[A-Z_][A-Z0-9_]*+|[(](%!~)|[)]|\g<B>)*+\g<G>' ||
               '(%:[^()~A-Z_"]++|"[A-Z0-9_]*+"|[A-Z_][A-Z0-9_]*+' ||
               '|[(](%!~)|[)]|\g<B>)*+~FROM \g<X>*+[)])))' ||
               '(%(DEFINE)(%<B>[(](%:[^()]++|\g<B>)*+[)])' ||
               '(%<V>VALUES\b *(%!BETWEEN\b|[(][(])(%:[^(),]++|\g<B>)*+[)])' ||
               '(%<X>(%!(%:[C]ONNECT|EMITS|EXCEPT|GROUP|INTERSECT|MINUS|UNION)' ||
               '\b)[A-Z0-9_"]++|[^()~A-Z0-9_"]|\g<B>)' ||
               '(%<G>\b' ||
               '(%:(%:[A]NY|SOME) |APPROXIMATE_COUNT_DISTINCT|AVG|CORR|COUNT' ||
               '|COVAR_POP|COVAR_SAMP|EVERY|MUL|PERCENTILE_(%:[C]ONT|DISC)' ||
               '|REGR_[A-Z0-9]+|ST_(%:[I]NTERSECTION|UNION)' ||
               '(%=[(](%:[^(),]++|\g<B>)*+[)])' ||
               '|FIRST_VALUE|GROUP_CONCAT|LAST_VALUE|LISTAGG|MAX|MEDIAN' ||
               '|MIN' ||
               '|STDDEV|STDDEV_POP|STDDEV_SAMP|SUM|VARIANCE|VAR_POP' ||
               '|VAR_SAMP)' ||
               '\g<B>(%! *(%:(%:[I]GNORE|RESPECT) NULLS *' ||
               '|WITHIN GROUP *\g<B> *)%+(%:[O]VER|KEEP)\b)))', '%', CHR(63)),
               '\1' || CHR(21)), '~FROM', 'FROM'),
             '\bORDER BY[ (]*`(FALSE|TRUE|NULL)\b', 'ORDER_BY_FALSE'),
             '\bCONVERT[(][A-Z0-9_ ]+([(][^()]*[)]){0,1}[A-Z0-9_ ]*,',
             'CONVERT(') AS S1,
           -- CASE and IF become calls, constants become empty literals
           REGEXP_REPLACE(REGEXP_REPLACE(LOCAL.S1, REPLACE(
             '\b(CASE|IF)\b *((WHEN|W(%! *W(HEN){0,1}\b))\b(%![.]) *){0,1}' ||
             '(NOT\b *){0,1}', '%', CHR(63)), 'CASE('),
             '\bEND(IF){0,1}\b', ')') AS S2,
           REGEXP_REPLACE(REGEXP_REPLACE(REPLACE(LOCAL.S2, '`NULL', 'NULL'),
             '`[A-Z_]+([(][0-9]*[)]){0,1}', ''''''),
             REPLACE('[)](%=["A-Z_])', '%', CHR(63)), ') ') AS S3,
           REGEXP_REPLACE(LOCAL.S3,
             '\b(OVER) *([(]([^()~]++|\g<2>)*+[)])', '\1{}') AS S4,
           -- the start of a function or column, and only of a column
           '(%=["A-Z_])(%<=[($,*+/|=<>{~[\x06-]|[^.A-Z0-9_"][ETW] ' ||
           '|\b(%:[B]Y|IN|ON|OR) |\b(%:[A]ND|NOT) ' ||
           '|\b(%:[E]LSE|FROM|LIKE|REGEXP_LIKE|THEN|WHEN) ' ||
           '|\bWHERE |\bJOIN_WHERE |\bBETWEEN |\bDISTINCT )' ||
           '(%!(%:[A]ND|BETWEEN|DISTINCT|ELSE|EXISTS|FROM|IN|IS|JOIN_WHERE|LIKE' ||
           '|NOT|NULL|ON|OR|ORDER|PARTITION|THEN|WHEN)\b)' ||
           '(%!["A-Z_][A-Z0-9_".]*+(%:[(]|[{][}]))' AS EXPR,
           LOCAL.EXPR || '(%!["A-Z_][A-Z0-9_".]*+[({])' AS COL,
           -- parts of the next patterns. N: a name, B: brackets without any
           -- T.C, C: text with columns of only one table, T: any text
           '(%(DEFINE)(%<N>["A-Z_][A-Z0-9_"]*+)' ||
           '(%<B>[(](%:[^()~"A-Z_]++|\g<N>(%![.])|\g<B>)*+[)])' ||
           '(%<C>(%:[^()~"A-Z_]++|(%:\2){0,1}+\g<N>(%![.])|[(]\g<C>[)])*+)' ||
           '(%<T>(%:[^()~]++|[(]\g<T>[)])*+))' AS PARTS,
           '(%<![A-Z0-9_".])(\g<N>)[(](%=(%:[^()~"A-Z_]++|\g<N>(%![.])' ||
           '|\g<B>|[(])*+((%:\g<N>[.])++)(\g<N>))' AS CALL_START,
           -- F(G(A.X), 1) becomes F{A.X}, and F(A.X, B.Y) with columns of two
           -- tables becomes F{ CHR(6) A.X CHR(11) B.Y}
           REGEXP_REPLACE(LOCAL.S4, REPLACE(LOCAL.CALL_START ||
             '\g<C>[)]' || LOCAL.PARTS, '%', CHR(63)), '\1{\2\3}') AS S5,
           REGEXP_REPLACE(LOCAL.S5, REPLACE(LOCAL.CALL_START ||
             '(%=(%:[^"A-Z_]++|\2\g<N>|\g<N>(%![.]))*+((%:\g<N>[.])++)(\g<N>))' ||
             '\g<T>[)]' || LOCAL.PARTS, '%', CHR(63)),
             '\1{' || CHR(6) || '\2\3' || CHR(11) || '\4\5}') AS S6,
           -- columns without a table name: the first one
           REGEXP_REPLACE(LOCAL.S6, REPLACE(
             '(%<![A-Z0-9_".])(\g<N>)[(](%=(%:[^()~"A-Z_]++' ||
             '|(%!' || LOCAL.COL || ')\g<N>|(%<K>[(](%:[^()~"A-Z_]++' ||
             '|(%!' || LOCAL.COL || ')\g<N>|\g<K>)*+[)])|[(])*+' ||
             LOCAL.COL || '(\g<N>))\g<T>[)]' || LOCAL.PARTS, '%', CHR(63)),
             '\1{\3}') AS S7,
           -- functions of constants are constants. COUNT(*) and window functions
           -- keep their name
           REGEXP_REPLACE(REGEXP_REPLACE(LOCAL.S7, REPLACE(
             '\b(COUNT)[(][*][)]|(\g<N>)[(]\g<T>[)](%= *OVER\b)' || LOCAL.PARTS,
             '%', CHR(63)), '\1\2{}'), REPLACE(
             '(%<![A-Z0-9_".])(%<! AS )\g<N>[(]\g<T>[)]' || LOCAL.PARTS,
             '%', CHR(63)), '''''') AS S8,
           -- not a problem: ORDER BY in a window, and ORDER BY with LIMIT (is
           -- reported as LIMIT)
           REGEXP_REPLACE(LOCAL.S8, REPLACE(
             '([A-Z0-9_"][(]|[(](%:[A-Z0-9_"]+ ){0,1}(%=(PARTITION|ORDER) BY\b))' ||
             '((%:[^()O]++|O(%!RDER BY\b)|([(](%:[^()]++|\g<-1>)*+[)]))*+)' ||
             'ORDER BY\b', '%', CHR(63)), '\1\3') AS S9,
           REGEXP_REPLACE(LOCAL.S9,
             '\bORDER( BY|_BY_FALSE)\b([^()]|([(]([^()]++|\g<-2>)*+[)]))*' ||
             '(LIMIT [(+]*[0-9]|[)] *(AS ){0,1}([A-Z0-9_"]+ ){0,1}WHERE ROWNUM\b)',
             '\5') AS S10,
           REGEXP_REPLACE(REPLACE(REPLACE(LOCAL.S10, '~', ''),
             'UNION ALL', 'UNION_ALL'),
             '([])}''])(["A-Z_])', '\1 \2') AS S11
    FROM CLEANED)
  GROUP BY VIEW_SCHEMA, VIEW_NAME
),
-- Step 5: mark the joins and conditions. The markers in the text:
--   #  start of a clause: #SELECT, #FROM, #LEFT JOIN, #WHERE
--   ON and USING of a join become @ON and @USING
--   $  in front of OR, at the start of (A OR B) and of NOT (...)
--   ~  the AND of BETWEEN
--   [ ] { }          brackets of calculations and of function calls
--   CHR(29) CHR(30)  brackets that do not matter
--   The patterns use the hexadecimal form, for example \x15 for CHR(21).
--   In front of a condition:
--   CHR(14)  an equality of columns of two tables
--   CHR(4)   the same with a function or a calculation
--   CHR(15)  another comparison with one table on each side
--   CHR(17)  any other condition with two tables, also OR and NOT
--   CHR(16)  additional: a column has no table name
--   CHR(20)  additional: the condition is also true for two NULL values
--   CHR(22)  the same equality in every branch of OR
--   CHR(19)  a condition with a column of the outer query
--   In front of a table:
--   CHR(21)  it has exactly one row, so a join with it is never a problem
--   CHR(25)  the first other table behind such tables
--   Others:
--   CHR(2)   a subselect in an expression
--   CHR(28)  behind the ON of an inner join
--   CHR(6)   in front of the first column in a function with columns of two
--            tables, CHR(11) between the two
--   CHR(7)   the text was cut here: too long, or too many joins in one
--            SELECT
--   Results of step 6: CHR(18) JOIN WITHOUT EQUALITY, CHR(5) CROSS JOIN,
--   CHR(4) JOIN ON EXPRESSION, CHR(23) CORRELATED SUBSELECT, CHR(3)
--   FUNCTION ON FILTER COLUMN, CHR(24) not a problem
MARKED AS (
  SELECT VIEW_SCHEMA, VIEW_NAME, MAX(SCOPE_SCHEMA) AS SCOPE_SCHEMA,
         MAX(TEXT_NAME) AS TEXT_NAME, MAX(TXT) AS TXT, MAX(M17) AS MARKED_TXT
  FROM (
    SELECT VIEW_SCHEMA, VIEW_NAME, SCOPE_SCHEMA, TEXT_NAME, TXT,
           -- # start of the next clause, @ start of a join condition, $ OR
           REGEXP_REPLACE(SHORT_TXT, REPLACE('\b(\g<J>(%=.)|(%:[C]ONNECT BY|EXCEPT|FROM|GROUP BY|HAVING' ||
             '|INTERSECT|(%<!\bREJECT |\bR_ECT )LIMIT|MINUS|ORDER BY' ||
             '|ORDER_BY_FALSE|PREFERRING|QUALIFY|SELECT|START WITH|UNION' ||
             '|UNION_ALL|WHERE|WINDOW)\b)(%(DEFINE)(%<J>(%:(%:[L]EFT' ||
             '|RIGHT|FULL) (%:[O]UTER )%|INNER |CROSS )%JOIN ))', '%', CHR(63)),
             '#\1') AS M1,
           REGEXP_REPLACE(REGEXP_REPLACE(LOCAL.M1, '\b(ON|USING)\b', '@\1'),
             '\b(OR)\b', '$\1') AS M2,
           -- A.X IN (B.X) is A.X = B.X
           REGEXP_REPLACE(LOCAL.M2, REPLACE('(%<!\bNOT) IN [(]((%!NULL[)])\g<P>%\g<N>(%:[{][^{}]*+' ||
             '[}])%+)[)](%(DEFINE)(%<N>["A-Z_][A-Z0-9_"]*+)' ||
             '(%<P>(%:\g<N>[.])++))', '%', CHR(63)),
             '=\1') AS M3,
           -- ~ is the AND of BETWEEN, in the reversed text
           REVERSE(REGEXP_REPLACE(REVERSE(LOCAL.M3), REPLACE(' DNA (%=(%:[^ ()]++|\g<RB>)++ NEEWTEB\b)(%(DEFINE)' ||
             '(%<RB>[)](%:[^()]++|\g<RB>)*+[(]))', '%', CHR(63)),
             '~')) AS M4,
           -- brackets that do not matter: CHR(8) for (A.X + 1), CHR(12) for
           -- (A.X = B.X AND ...), (A JOIN B ON ...), (SELECT ... UNION ALL ...)
           REGEXP_REPLACE(LOCAL.M4, REPLACE('(%<=[=<>*+/|~([-]|[@]ON |\bOR |\bAND |\bNOT |WHERE ' ||
             '|\bLIKE |\bBETWEEN )[(](%=(%<Q>(%:[^()=<>$@#, ]++' ||
             '|[(]\g<Q>[)])*+)[)])(%(DEFINE))', '%', CHR(63)),
             CHR(8) || '(') AS M5,
           REGEXP_REPLACE(LOCAL.M5, REPLACE('(%<!\x08)[(](%=[(\x08]*+["A-Z_](%:[^()#]++|\g<B>)*+#\g<J>' ||
             '|(%<=#FROM [(]|JOIN [(])(%![(]*+(%:[I]MPORT|TABLE|VALUES' ||
             '|WITH)\b|(%=[(]++#SELECT)\g<B> %(%:[)]|#(%!\g<J>)))' ||
             '[("A-Z_]|(%<=[@]ON [(]|\bAND [(]|\bOR [(]|WHERE [(]' ||
             '|HAVING [(]|QUALIFY [(]|[(][(]|\x0C[(])(%:[^()$#,]++' ||
             '|\g<B>)++[)](%![][*+/|=<>-]| (%:[B]ETWEEN|IN|IS|LIKE|NOT' ||
             '|REGEXP_LIKE)\b)|(%<=#UNION_ALL [(]|#UNION_ALL [(][(])' ||
             '\g<CH>[)](%! %#INTERSECT)|(%<=[(][(]|\bAS [(]|\bAS \x15[(]' ||
             '|[)] [(])\g<CH>[)]++ %#UNION_ALL)(%(DEFINE)' ||
             '(%<B>[(](%:[^()]++|\g<B>)*+[)])(%<J>(%:(%:[L]EFT|RIGHT' ||
             '|FULL) (%:[O]UTER )%|INNER |CROSS )%JOIN )' ||
             '(%<SE>#SELECT (%:[^()#]++|\g<B>|#(%!EXCEPT|INTERSECT|LIMIT' ||
             '|MINUS|ORDER|SELECT|UNION))*+)(%<CH>(%:\g<SE>' ||
             '|[(]\g<CH>[)] %+)(%:#UNION_ALL (%:\g<SE>' ||
             '|[(]\g<CH>[)] %+))*+))', '%', CHR(63)),
             CHR(12) || '(') AS M6,
           -- $ at the start of (... OR ...) and NOT (...)
           REGEXP_REPLACE(LOCAL.M6, REPLACE('(%<![\x08\x0C])[(](%<=[@]ON [(]|\bAND [(]|\bOR [(]' ||
             '|WHERE [(]|HAVING [(]|QUALIFY [(]|\bNOT [(]|[(][(])' ||
             '(%=(%![#]SELECT|WITH\b)(%:[^()#,]++|\g<B>)*+[)])(%(DEFINE)' ||
             '(%<B>[(](%:[^()]++|\g<B>)*+[)]))', '%', CHR(63)),
             '($') AS M7,
           -- the closing brackets, in the reversed text
           REGEXP_REPLACE(REVERSE(LOCAL.M7), REPLACE('[)](%=(%<Q>(%:[^()]++|[)]\g<Q>[(])*+)[(]([\x08\x0C]))' ||
             '(%(DEFINE))', '%', CHR(63)),
             '\2)') AS M8,
           REPLACE(REPLACE(REPLACE(REPLACE(REVERSE(LOCAL.M8),
             CHR(8) || '(', '['), ')' || CHR(8), ']'),
             CHR(12) || '(', CHR(29)), ')' || CHR(12), CHR(30)) AS M9,
           -- $ at the start of ON ... OR ...
           REGEXP_REPLACE(LOCAL.M9, REPLACE('((%:[@]ON|#WHERE) )(%=(%:[^()#@$]++|\g<B>)*+[$])(%(DEFINE)' ||
             '(%<B>[(](%:[^()]++|\g<B>)*+[)]))', '%', CHR(63)),
             '\1$') AS M10,
           -- CHR(14) in front of an equality of two tables, for example A.X = B.X
           REGEXP_REPLACE(LOCAL.M10, REPLACE('(%:([ ($\x1D])(%<!NOT ))(%=(%=\g<K>*+(%<T>\g<P>))(%:\g<K>' ||
             '|\k<T>\g<N>(%![.{(]))*+=(%=\g<K>*+\x06%(%!\k<T>)\g<P>)' ||
             '(%:\g<K>|(%!\k<T>)\g<P>\g<N>(%![.{(])|\x06(%!\k<T>)' ||
             '\g<P>\g<N>\x0B(%!\k<T>)\g<P>\g<N>)*+\g<Z>' ||
             '|(%=[^ (),=]*+=\g<K>*+(%<U>\g<P>))(%=\g<K>*+\x06%(%!\k<U>)' ||
             '\g<P>)(%:\g<K>|(%!\k<U>)\g<P>\g<N>(%![.{(])|\x06(%!\k<U>)' ||
             '\g<P>\g<N>\x0B(%!\k<U>)\g<P>\g<N>)*+=(%:\g<K>' ||
             '|\k<U>\g<N>(%![.{(]))*+\g<Z>|[[]*+ST_(%:[C]ONTAINS|CROSSES' ||
             '|EQUALS|INTERSECTS|OVERLAPS|TOUCHES|WITHIN)[{]\x06[^{}]*+' ||
             '[}][]]*+\g<Z>)(%(DEFINE)(%<N>["A-Z_][A-Z0-9_"]*+)' ||
             '(%<P>(%:\g<N>[.])++)(%<K>[][0-9.''e*+/|{}-]|\g<N>(%=[{])' ||
             '|NULL(%![A-Z0-9_.{(]))(%<Z>(%=[ )#@$,\x1D\x1E]|\z)' ||
             '(%! IS )))', '%', CHR(63)),
             '\1' || CHR(14)) AS M11,
           -- CHR(16) in front of it if a column has no table name (or only special characters)
           REGEXP_REPLACE(LOCAL.M11, REPLACE('(%:([ ($\x1D])(%<!NOT ))(%=[^ (),=<>]*+=[^ (),=<>]*+\g<Z>)' ||
             '(%=\g<K>*+\x06%\g<N>)(%=[^ =]*+=\g<K>*+\x06%\g<N>)' ||
             '(%=(%:[^ (),"A-Z_]++|\g<N>(%=[{])|NULL\b|\g<P>\g<N>)*+' ||
             '\g<N>|[^ (),]*%(%<![A-Z0-9_"])["_]++[.])(%(DEFINE)' ||
             '(%<N>["A-Z_][A-Z0-9_"]*+)(%<P>(%:\g<N>[.])++)' ||
             '(%<K>[][0-9.''e*+/|{}-]|\g<N>(%=[{])|NULL(%![A-Z0-9_.{(]))' ||
             '(%<Z>(%=[ )#@$,\x1D\x1E]|\z)(%! IS )))', '%', CHR(63)),
             '\1' || CHR(16) || CHR(14)) AS M12,
           -- CHR(4) instead of CHR(14): with a function or calculation
           REGEXP_REPLACE(LOCAL.M12, REPLACE('\x0E(%![[]*+ST_(%:[C]ONTAINS|CROSSES|EQUALS|INTERSECTS|OVERLAPS' ||
             '|TOUCHES|WITHIN)[{]|[[]*+\g<P>%+\g<N>[]]*+=[[]*+\g<P>%+' ||
             '\g<N>[]]*+\g<Z>)(%(DEFINE)(%<N>["A-Z_][A-Z0-9_"]*+)' ||
             '(%<P>(%:\g<N>[.])++)(%<Z>(%=[ )#@$,\x1D\x1E]|\z)(%! IS )))', '%', CHR(63)),
             CHR(4)) AS M13,
           -- CHR(15): another comparison of two tables, for example A.X > B.X
           REGEXP_REPLACE(LOCAL.M13, REPLACE('(%:([ ($\x1D])(%<!NOT ))(%=(%=\g<K>*+(%<T>\g<P>))(%:\g<K>' ||
             '|\k<T>\g<N>(%![.{(]))*+(%:<>|[<>]=%| (%:[R]EGEXP_)%LIKE )' ||
             '(%=\g<K>*+(%<U>(%!\k<T>)\g<P>))(%:\g<K>' ||
             '|\k<U>\g<N>(%![.{(]))*+\g<Z>)(%(DEFINE)' ||
             '(%<N>["A-Z_][A-Z0-9_"]*+)(%<P>(%:\g<N>[.])++)' ||
             '(%<K>[][0-9.''e*+/|{}-]|\g<N>(%=[{])|NULL(%![A-Z0-9_.{(]))' ||
             '(%<Z>(%=[ )#@$,\x1D\x1E]|\z)(%! IS )))', '%', CHR(63)),
             '\1' || CHR(15)) AS M14,
           -- CHR(17): any other condition with columns of two tables
           REGEXP_REPLACE(LOCAL.M14, REPLACE('((%:[@]ON|#WHERE|\bAND) \x1D*+)(%=(%:(%=[$]' ||
             '|(%:[N]OT )%[(][$])(%:[^("A-Z_#@]++|\g<W>|[(](%!#)' ||
             '|\g<B>)*+|(%:[^("A-Z_#@]++|(%!AND )\g<W>|[(](%!#)' ||
             '|\g<B>)*+)(%<T>(%!AND )(%:\g<P>|\g<N>)))(%:(%=[$])' ||
             '(%!(%:[^()"A-Z_#@,]++|\g<W>|\g<C>|\g<D>)*+(%:[)#@,]|\z))' ||
             '|(%=(%:[N]OT )%[(][$])(%!(%:[N]OT )%\g<D>)' ||
             '|(%!(%:[N]OT )%(%:[$\x04\x0E\x0F\x10]|[(](%![^()#$@ ]++' ||
             '[)] |#SELECT))|\g<UC>)(%!(%:[^()"A-Z_#@, ]++| (%!AND ' ||
             '|[$]OR )|\g<W>|\g<C>|\g<D>)*+(%:[)#@,]| AND | [$]OR |\z)))' ||
             '(%(DEFINE)(%<N>["A-Z_][A-Z0-9_"]*+)(%<P>(%:\g<N>[.])++)' ||
             '(%<B>[(](%:[^()]++|\g<B>)*+[)])(%<K>[][0-9.''e*+/|{}-]' ||
             '|\g<N>(%=[{])|NULL(%![A-Z0-9_.{(]))' ||
             '(%<Z>(%=[ )#@$,\x1D\x1E]|\z)(%! IS ))(%<W>(%:[A]ND|BETWEEN' ||
             '|DISTINCT|ELSE|ESCAPE|EXISTS|IN|IS|JSON|LIKE|NOT|NULL|OR' ||
             '|REGEXP_LIKE|THEN|WHEN)(%![A-Z0-9_".])|\g<N>(%=[{(]))' ||
             '(%<C>\k<T>(%:(%<=[.])\g<N>|(%![A-Z0-9_".{(])))' ||
             '(%<D>[(](%:#(%:[^()]++|\g<B>)*+|(%:[^()"A-Z_]++|\g<W>' ||
             '|\g<C>|\g<D>)*+)[)])(%<UC>(%:\g<K>|\g<N>(%![.{(]))++' ||
             '(%:[<>]=%|=| (%:[N]OT )%(%:[B]ETWEEN|IN|LIKE' ||
             '|REGEXP_LIKE) )(%:[^()"A-Z_#@, ]++|[(][^()"A-Z_#@]*+[)])*+' ||
             '\g<Z>|[^()"A-Z_#@, ]++(%:[<>]=%|=)(%:\g<K>' ||
             '|\g<N>(%![.{(]))++\g<Z>))', '%', CHR(63)),
             '\1' || CHR(17)) AS M15,
           -- more than 1000 tables or 5000 join conditions in one SELECT: cut the text
           REGEXP_REPLACE(LOCAL.M15, REPLACE('((%=#\g<J>)\g<JX>{10}|#FROM \g<CX>{10}|[#@]\g<MX>{50})' ||
             '[^\x07]++\x07%+(%(DEFINE)(%<J>(%:(%:[L]EFT|RIGHT' ||
             '|FULL) (%:[O]UTER )%|INNER |CROSS )%JOIN )' ||
             '(%<JX>(%:#\g<J>[^#]*+){100})(%<CX>(%:[^#,()]*+,){100})' ||
             '(%<MX>(%:[^#@\x04\x0E\x0F\x11]*+[\x04\x0E\x0F\x11]){100}))', '%', CHR(63)),
             '\1' || CHR(7)) AS M16,
           -- CHR(21): DUAL together with other tables, it has exactly one row
           REGEXP_REPLACE(LOCAL.M16, REPLACE('(\bFROM (%=DUAL(%: AS)%+(%: ["A-Z_][A-Z0-9_"]*+)%+ %(%:,' ||
             '|#(%:[L]EFT|RIGHT|FULL|INNER|CROSS|JOIN)\b))|\bJOIN |,)' ||
             '(%=DUAL(%![A-Z0-9_".({]))', '%', CHR(63)),
             '\1' || CHR(21)) AS M17
    FROM SHORTENED)
  GROUP BY VIEW_SCHEMA, VIEW_NAME
),
-- Step 6: judge the joins and conditions
JUDGED AS (
  SELECT VIEW_SCHEMA, VIEW_NAME, MAX(SCOPE_SCHEMA) AS SCOPE_SCHEMA,
         MAX(TEXT_NAME) AS TEXT_NAME, MAX(N5) AS TABLE_NAMES,
         CASE WHEN MAX(SCOPE_SCHEMA) IS NOT NULL THEN MAX(N4) END AS NO_SCHEMA,
         MAX(TXT) AS TXT, MAX(M44) AS MARKED_TXT
  FROM (
    SELECT VIEW_SCHEMA, VIEW_NAME, SCOPE_SCHEMA, TEXT_NAME, TXT,
           -- only the FROM lists
           REGEXP_REPLACE(MARKED_TXT,
             REPLACE('(#(%!FROM |(%:[A-Z]++ ){0,2}JOIN )|(%!\A)\G\g<B>)' ||
             '(%:[^()#]++|\g<BN>)*+(%(DEFINE)(%<B>[(](%:[^()]++|\g<B>)*+' ||
             '[)])(%<BN>[(](%:[^()#]++|\g<BN>)*+[)]))', '%', CHR(63)), '\1') AS N0,
           -- CHR(26): a table with a schema, or a name without a schema that is
           -- not a WITH part, DUAL or a system table (reversed text)
           REVERSE(REGEXP_REPLACE(REVERSE(LEFT(LOCAL.N0, 1300000)), REPLACE('(%<![A-Z0-9_".{(])(%<![(\x15] SA )(%!(%:[S]EULAV|TROPMI' ||
             '|HTIW|ELBAT|LAUD)(%![A-Z0-9_"]))' ||
             '(%:[A-Z0-9_"]++[.][A-Z0-9_"]++(%=\g<P>)|(%<Q>[A-Z0-9_"]*+' ||
             '(%<=["A-Z_]))(%<!_AXE)(%=(%<P>[[(\x15\x1D]*+' ||
             '(%: MORF#(%! %(%:(%:\g<RB>|[}][^{}]*+[{]) %OTNI )%TROPMI)' ||
             '| NIOJ[ #]|,\g<F>)))(%!(%:[^()]++' ||
             '|\g<RB>(%!\x15%+ SA (%:[}][^{}]*+[{])%+' ||
             '\k<Q>(%![A-Z0-9_"])(%!(%:[.][A-Z0-9_"]++)*+ WEIV ))' ||
             '|[(])*+\g<RB>\x15%+ SA (%:[}][^{}]*+' ||
             '[{])%+\k<Q>(%![A-Z0-9_"])(%!(%:[.][A-Z0-9_"]++)*+ WEIV )))' ||
             '(%(DEFINE)(%<RB>[)](%:[^()]++|\g<RB>)*+[(])(%<F>(%:[^()#]++|\g<RB>|(%<=NIOJ|RENNI|TFEL' ||
             '|THGIR|LLUF|SSORC)#)*+(%:(%<=MORF)#|[(](%=[(\x15\x1D]*+' ||
             '(%: MORF#| NIOJ[ #]|,\g<F>)))))', '%', CHR(63)),
             '\0' || CHR(26))) AS N1,
           -- the names without a schema, for example ,T1,T2,T1,
           REGEXP_REPLACE(REGEXP_REPLACE(LOCAL.N1 || ' ', REPLACE(
             '(%:[^\x1A]++|\x1A[A-Z0-9_"]++[.])*+(%:\x1A([A-Z0-9_"]++)|\z)',
             '%', CHR(63)), ',\1'),
             REPLACE('^(%=.{4001})(.{1,4000},).+$', '%', CHR(63)), '\1...,') AS N2,
           -- every name once, at most 200 characters
           REVERSE(REGEXP_REPLACE(REVERSE(LOCAL.N2), REPLACE(
             ',([^,]++)(%=,(.*,)%\1,)', '%', CHR(63)), '')) AS N3,
           REPLACE(REPLACE(REGEXP_REPLACE(TRIM(BOTH ',' FROM LOCAL.N3),
             REPLACE('^(%=.{201})(.{1,200}),.+$', '%', CHR(63)), '\1,...'),
             ',', ', '), '"_', '"') AS N4,
           -- all names without quotes, for example ,S1.T1,T1,S2.T2,
           REPLACE(REPLACE(REGEXP_REPLACE(LOCAL.N1 || ' ', REPLACE(
             '[^\x1A]*+(%:\x1A([A-Z0-9_".]++)|\z)', '%', CHR(63)), ',\1'),
             '"_', ''), '"', '') AS N5,
           -- names of WITH parts with exactly one row, for example |P|Q|. None if
           -- they have more than 20000 characters: Exasol does not accept a
           -- pattern that is too large
           REGEXP_REPLACE(REGEXP_REPLACE(REVERSE(MARKED_TXT), REPLACE(
             '[^\x15]*+(%:\x15(%: SA (%:[}][^{}]*+[{])%+' ||
             '([A-Z0-9_"]++)(%!(%:[.][A-Z0-9_"]++)*+ WEIV ))%+|\z)', '%', CHR(63)),
             '|\1'), '^.{20001,}$', '|') AS M18,
           -- CHR(21): a table with exactly one row is never a problem. The step
           -- stops at once if there is no WITH part with one row
           REGEXP_REPLACE(MARKED_TXT, REPLACE(
             '\A(%!(%:[^\x15]++|(%<! AS )\x15)*+\x15)(*COMMIT)(*F)' ||
             '|(\b(FROM|JOIN) |,)(%=["A-Z_])(', '%', CHR(63)) || REVERSE(LOCAL.M18) ||
             REPLACE(')(%![A-Z0-9_".])', '%', CHR(63)), '\1' || CHR(21) || '\3') AS M19,
           -- a subselect that reads only such tables has one row, too (two rounds)
           REGEXP_REPLACE(LOCAL.M19, REPLACE('\A(%![^\x15]*+\x15)(*COMMIT)(*F)|((%:\b(%:[F]ROM|JOIN|AS) ' ||
             '|,))(%=[(]#SELECT (%!(%:[^()# ]++|\g<B>' ||
             '| (%!EMITS\b))*+ EMITS\b)(%:[^()#]++' ||
             '|\g<B>)*+#FROM \x15(%:[^()#,]++|\g<B>|(%:#\g<J>|,)\x15)*+' ||
             '(%:#WHERE (%:[^()#]++|\g<B>)*+)%[)])(%(DEFINE)' ||
             '(%<B>[(](%:[^()]++|\g<B>)*+[)])(%<J>(%:(%:[L]EFT|RIGHT' ||
             '|FULL) (%:[O]UTER )%|INNER |CROSS )%JOIN ))', '%', CHR(63)),
             '\1' || CHR(21)) AS M20,
           REGEXP_REPLACE(REGEXP_REPLACE(REVERSE(LOCAL.M20), REPLACE(
             '[^\x15]*+(%:\x15(%: SA (%:[}][^{}]*+[{])%+' ||
             '([A-Z0-9_"]++)(%!(%:[.][A-Z0-9_"]++)*+ WEIV ))%+|\z)', '%', CHR(63)),
             '|\1'), '^.{20001,}$', '|') AS M21,
           REGEXP_REPLACE(LOCAL.M20, REPLACE(
             '\A(%!(%:[^\x15]++|(%<! AS )\x15)*+\x15)(*COMMIT)(*F)' ||
             '|(\b(FROM|JOIN) |,)(%=["A-Z_])(', '%', CHR(63)) || REVERSE(LOCAL.M21) ||
             REPLACE(')(%![A-Z0-9_".])', '%', CHR(63)), '\1' || CHR(21) || '\3') AS M22,
           REGEXP_REPLACE(LOCAL.M22, REPLACE('\A(%![^\x15]*+\x15)(*COMMIT)(*F)|((%:\b(%:[F]ROM|JOIN|AS) ' ||
             '|,))(%=[(]#SELECT (%!(%:[^()# ]++|\g<B>' ||
             '| (%!EMITS\b))*+ EMITS\b)(%:[^()#]++' ||
             '|\g<B>)*+#FROM \x15(%:[^()#,]++|\g<B>|(%:#\g<J>|,)\x15)*+' ||
             '(%:#WHERE (%:[^()#]++|\g<B>)*+)%[)])(%(DEFINE)' ||
             '(%<B>[(](%:[^()]++|\g<B>)*+[)])(%<J>(%:(%:[L]EFT|RIGHT' ||
             '|FULL) (%:[O]UTER )%|INNER |CROSS )%JOIN ))', '%', CHR(63)),
             '\1' || CHR(21)) AS M23,
           REGEXP_REPLACE(REGEXP_REPLACE(REVERSE(LOCAL.M23), REPLACE(
             '[^\x15]*+(%:\x15(%: SA (%:[}][^{}]*+[{])%+' ||
             '([A-Z0-9_"]++)(%!(%:[.][A-Z0-9_"]++)*+ WEIV ))%+|\z)', '%', CHR(63)),
             '|\1'), '^.{20001,}$', '|') AS M24,
           REGEXP_REPLACE(LOCAL.M23, REPLACE(
             '\A(%!(%:[^\x15]++|(%<! AS )\x15)*+\x15)(*COMMIT)(*F)' ||
             '|(\b(FROM|JOIN) |,)(%=["A-Z_])(', '%', CHR(63)) || REVERSE(LOCAL.M24) ||
             REPLACE(')(%![A-Z0-9_".])', '%', CHR(63)), '\1' || CHR(21) || '\3') AS M25,
           -- CHR(25): the first table behind tables with one row (reversed text)
           REGEXP_REPLACE(REVERSE(LOCAL.M25), REPLACE('(%<!\x15) NIOJ(%=(%: [A-Z ]++)%+#(%:(%:(%:[^()#@,]++' ||
             '|\g<RB>)*+(%<=NO)[@] )%+(%:[^()#@,\x15]++|\g<RB>)*+' ||
             '\x15 NIOJ(%: [A-Z ]++)%+#)*+(%:[^()#@,\x15]++|\g<RB>)*+' ||
             '\x15(%: MORF#|,|\x1D NIOJ\b))(%(DEFINE)(%<RB>[)](%:[^()]++' ||
             '|\g<RB>)*+[(]))', '%', CHR(63)),
             CHR(25) || '\0') AS M26,
           -- only the table with one row is converted, for example
           -- A.D = ADD_DAYS(P.D, -1): a normal equality (reversed text).
           -- It stops at once if no table has exactly one row
           REGEXP_REPLACE(LOCAL.M26, REPLACE('\A(%![^\x15]*+\x15)(*COMMIT)(*F)|(%<![^ ()#@,$\x1D\x1E])' ||
             '((%:[A-Z0-9_"]++(%:[.][A-Z0-9_"]++)*+=(%=[]0-9''e*+/' ||
             '|{}-]))%+(%=[^ =.]*+[.](%<Q>[A-Z0-9_"]++)(%![.]))' ||
             '(%:[][0-9''e*+/|{}-]|(%<=[{])[A-Z0-9_"]++|[A-Z0-9_"]++' ||
             '[.]\k<Q>(%![A-Z0-9_".]))++(%:=[A-Z0-9_"]++' ||
             '(%:[.][A-Z0-9_"]++)*+)%+)\x04(%=(%:[^()#]|\g<RB>|[(]' ||
             '|(%<=NIOJ|RENNI|TFEL|THGIR|LLUF|SSORC' ||
             '|EREHW)#)*%(%<![A-Z0-9_".])\k<Q>(%: SA)%+' ||
             '(%: %(%:[A-Z0-9_"]++|\g<RB>))%+\x15)(%(DEFINE)' ||
             '(%<RB>[)](%:[^()]++|\g<RB>)*+[(]))', '%', CHR(63)),
             '\1' || CHR(14)) AS M27,
           -- CHR(19): a condition in WHERE with a column of the outer query
           REGEXP_REPLACE(LOCAL.M27, REPLACE('[.](%<Q>[A-Z0-9_"]++(%:[.][A-Z0-9_"]++)%+)(%<=[A-Z_"])' ||
             '(%![A-Z0-9_".])(%:(%=[^ (),\x04\x0E\x0F]*+' ||
             '[\x04\x0E\x0F][\x10\x16]*+(%:[^()#@]++|\g<RB>|[(])*+' ||
             '(%<=EREHW)# (%:[^()#]|\g<RB>|(%<=NIOJ|RENNI|TFEL|THGIR' ||
             '|LLUF|SSORC)#)*%(%<=[#@] |[,{\x1E])\k<Q>(%![A-Z0-9_"])' ||
             '(%:[.][A-Z0-9_"]++)*+(%![A-Z0-9_".=<>*+/|-]))(*SKIP)(*F)' ||
             '|(%<R>[^ (),\x04\x0E\x0F]*+[\x04\x0E\x0F][\x10\x16]*+)' ||
             '(%=(%:[^()#@]++|\g<RB>|[(])*+(%<=EREHW)#))(%(DEFINE)' ||
             '(%<RB>[)](%:[^()]++|\g<RB>)*+[(]))', '%', CHR(63)),
             '.\1\2' || CHR(19)) AS M28,
           -- CHR(22): the same equality in all branches of an OR, not in ON
           REGEXP_REPLACE(REVERSE(LOCAL.M28), REPLACE('(%<=[ ($\x1D\x13])([\x04\x0E])(%=(%<Q>[^ ()\x1E]++)' ||
             '(%:[^()#@$]++|\g<B>)*+(%:[$]OR (%:[^()#@$]' ||
             '|\g<B>)*%[\x04\x0E]\k<Q>(%=[ )#\x1E]|\z)(%:[^()#@$]++' ||
             '|\g<B>)*+)++(%:[)#]|\z))(%(DEFINE)(%<B>[(](%:[^()]++' ||
             '|\g<B>)*+[)]))', '%', CHR(63)),
             CHR(22) || '\1') AS M29,
           REGEXP_REPLACE(REVERSE(LOCAL.M29), REPLACE('\x16(%=(%:[^()#@$]++|\g<RB>)*+(%:(%<=RO)[$]' ||
             '|[$](%:[^()#@]++|\g<RB>|[(])*+(%<=NO)[@]))(%(DEFINE)' ||
             '(%<RB>[)](%:[^()]++|\g<RB>)*+[(]))', '%', CHR(63)),
             '') AS M30,
           -- CHR(28) behind the ON of an inner join
           REGEXP_REPLACE(LOCAL.M30, REPLACE(' NO[@](%=(%<RT>(%:[^()#@]++|\g<RB>|(%<=SSORC)#|(%<=NO' ||
             '|GNISU)[@]\g<RT>#)*+)(%<=NIOJ|RENNI)#)(%(DEFINE)' ||
             '(%<RB>[)](%:[^()]++|\g<RB>)*+[(]))', '%', CHR(63)),
             CHR(28) || '\0') AS M31,
           -- CHR(20): A.X = B.X OR (A.X IS NULL AND B.X IS NULL), only a
           -- good join in the ON of an inner join
           REGEXP_REPLACE(REVERSE(LOCAL.M31), REPLACE('([@]ON \x1C(%=(%:[^()#@$]|\g<B>)*%[(]%[$](%:[^#@]*%\x10' ||
             '|[^#@$]*%(%<![A-Z0-9_"])(%<T>\g<N>)' ||
             '[.][^#@$]*%(%<![A-Z0-9_"])(%!\k<T>[.])(%<U>\g<N>)[.]))' ||
             '(%!(%:[^()#@\x0F]++|\g<B>|\x0F(%!(%=(%:(%! AND )' ||
             '[^()#@])*%(%<![A-Z0-9_"])\k<T>[.])(%=(%:(%! AND )' ||
             '[^()#@])*%(%<![A-Z0-9_"])\k<U>[.])))*+\x0F)(%:[^()#@$]' ||
             '|\g<B>)*%)(%=[(]\g<Y>[)]|\g<Y>(%: %[#@,)]|\z))(%(DEFINE)' ||
             '(%<Y>[$]\x1D*+(%:\x10%+[\x04\x0E][[]*+(%<a>[A-Z0-9_".{}*+/' ||
             '|''-]++)[]]*+=[[]*+(%<b>[A-Z0-9_".{}*+/|''-]++)[]]*+' ||
             '[\x0E\x1D\x1E]*+ [$]OR [\x0E\x1D\x1E]*+(%:[[]*+' ||
             '\k<a>[]]*+ IS NULL[\x0E\x1D\x1E]*+ AND [\x0E\x1D\x1E]*+' ||
             '[[]*+\k<b>[]]*+ IS NULL|[[]*+' ||
             '\k<b>[]]*+ IS NULL[\x0E\x1D\x1E]*+ AND [\x0E\x1D\x1E]*+' ||
             '[[]*+\k<a>[]]*+ IS NULL)|(%:[[]*+(%<c>[A-Z0-9_".{}*+/' ||
             '|''-]++)[]]*+ IS NULL[\x0E\x1D\x1E]*+ AND [\x0E\x1D\x1E]*+' ||
             '[[]*+(%<d>[A-Z0-9_".{}*+/|''-]++)[]]*+ IS NULL)' ||
             '[\x0E\x1D\x1E]*+ [$]OR \x1D*+\x10%+[\x04\x0E](%:[[]*+' ||
             '\k<c>[]]*+=[[]*+\k<d>[]]*+|[[]*+\k<d>[]]*+=[[]*+' ||
             '\k<c>[]]*+))[\x0E\x1D\x1E]*+))(%(DEFINE)' ||
             '(%<N>["A-Z_][A-Z0-9_"]*+)(%<B>[(](%:[^()]++|\g<B>)*+[)]))', '%', CHR(63)),
             '\1' || CHR(20)) AS M32,
           -- CHR(18): a table without an equality to another table
           REGEXP_REPLACE(LOCAL.M32, REPLACE('#(%=(%<C>CROSS )%(%:(%:(%:[L]EFT|RIGHT|FULL)(%<L> )' ||
             '(%:[O]UTER )%|INNER )%)JOIN (%![\x15\x19])' ||
             '(%:(%:(%:[^()#@ ,]|\g<B>)*+ )*%[\x15\x19\x1D]*+' ||
             '(%:\g<N>[.])*+(%<T>\g<N>)(%:[{][^{}]*+[}])%+\x1E*+' ||
             '|[\x15\x19\x1D ]*+\g<B>\x1E*+(%= %[\x05\x12]%(%:[#,)@]' ||
             '|\z)))(%(<C>)(%= %(%:[\x05\x12]%[#,)]|\z))' ||
             '|(%: %[@]ON (%!\g<WO>)|(%= %[\x05\x12]%#\g<J>)' ||
             '(%=\g<NX>[@]ON (%!(%:[^()#@$]|\g<B>)*%[\x04\x0E\x14]))))' ||
             '(%(<L>)|(%!\g<A>#WHERE \g<WW>)(%!\g<V>)))(%(DEFINE)' ||
             '(%<N>["A-Z_][A-Z0-9_"]*+)(%<B>[(](%:[^()]++|\g<B>)*+[)])' ||
             '(%<K>[][0-9.''e*+/|{}-]|\g<N>(%=[{])|NULL(%![A-Z0-9_.{(]))' ||
             '(%<Z>(%=[ )#@$,\x1D\x1E]|\z)(%! IS ))(%<J>(%:(%:[L]EFT' ||
             '|RIGHT|FULL) (%:[O]UTER )%|INNER |CROSS )%JOIN )' ||
             '(%<A>(%:[^()#]++|\g<B>|#\g<J>)*+)(%<NX>(%:[^()#@]++|\g<B>' ||
             '|#CROSS JOIN |#(%!CROSS)\g<J>\g<NX>[@](%:[O]N' ||
             '|USING) (%:[^()#@]++|\g<B>)*+)*+)(%<O>(%:\g<K>' ||
             '|(%:\g<N>[.])%\k<T>[.]\g<N>(%![.{(]))*+)' ||
             '(%<H>\x10[\x04\x0E]|[\x04\x0E](%:\g<O>=' ||
             '|[^ (),=]*+=\g<O>\g<Z>))(%<HO>\g<H>' ||
             '|\x0E[[]*+ST_(%:[C]ONTAINS|CROSSES|EQUALS|INTERSECTS|OVERLAPS' ||
             '|TOUCHES|WITHIN)[{][^ ]*%[\x06\x0B]\k<T>[.]' ||
             '|\x14[(]%[$][^)#@]*%(%:\x10|(%<![A-Z0-9_"])\k<T>[.]))' ||
             '(%<WO>(%:[^()#@$\x04\x0E\x10\x14]++|\g<B>|(%!\g<HO>)' ||
             '[\x04\x0E\x10\x14])*+\g<HO>)(%<G>[$](%:[^()#$]' ||
             CAST('|\g<B>)*%(%<!\x13)\x16\g<H>)' AS VARCHAR(4000)) ||
             '(%<WW>(%:[^()#@$\x04\x0E\x10\x13]++|(%![(]\g<G>)\g<B>' ||
             '|\x13[\x10\x16]*+[\x04\x0E]|(%!\g<H>)[\x04\x0E\x10])*+' ||
             '(%:\g<H>|[(]%\g<G>))(%<OU>(%:\g<K>' ||
             '|(%:\g<N>[.])%\k<U>[.]\g<N>(%![.{(]))*+)(%<V>(%:[^()#]++' ||
             '|\g<B>|#\g<J>)*%#(%:(%<LO>LEFT |RIGHT |FULL )(%:[O]UTER )%' ||
             '|INNER )%JOIN (%>(%=(%:[^()#@]|\g<B>)*%(%<![A-Z0-9_"])' ||
             '(%<VT>\g<N>)(%:[{][^{}]*+[}])%+\x1E*+ %[@]ON )|)' ||
             '\g<NX>[@]ON (%:(%(<LO>)(%!)|(%=(%:[^()#@$]' ||
             '|\x14[(]%[$](%:(%:[^()#@$]|\g<B>)*+[$]OR )%' ||
             '|\g<B>)*%\x10[\x04\x0E])(%=(%:[^()#@$]' ||
             '|\x14[(]%[$](%:(%:[^()#@$]|\g<B>)*+[$]OR )%' ||
             '|\g<B>)*%[\x04\x0E](%:[^()#@$]|\x14[(]%[$](%:(%:[^()#@$]' ||
             '|\g<B>)*+[$]OR )%|\g<B>)*%[\x04\x0E]))|(%=(%:[^()#@$]' ||
             '|\x14[(]%[$](%:(%:[^()#@$]|\g<B>)*+[$]OR )%' ||
             '|\g<B>)*%[\x04\x0E](%=[^ ,]*%(%<![A-Z0-9_"])\k<T>[.])' ||
             '(%=[^ ,]*%(%<![A-Z0-9_"])(%!\k<T>[.])(%<U>(%(<VT>)\k<VT>' ||
             '|\g<N>))[.])(%:\g<OU>=|[^ (),=]*+=\g<OU>\g<Z>))(%:(%(<LO>)' ||
             '(%!)|(%=(%:[^()#@$]|\x14[(]%[$](%:(%:[^()#@$]|\g<B>)*+' ||
             '[$]OR )%|\g<B>)*%[\x04\x0E](%=[^ ,]*%(%<![A-Z0-9_"])' ||
             '\k<U>[.])(%![^ ,]*%(%<![A-Z0-9_"])\k<T>[.])))' ||
             '|(%=\g<A>#WHERE (%:[^()#@$\x13]|\x13[\x10\x16]*+' ||
             '[\x04\x0E\x0F]|\g<B>)*%[\x04\x0E](%=[^ ,]*%(%<![A-Z0-9_"])' ||
             '\k<U>[.])(%![^ ,]*%(%<![A-Z0-9_"])\k<T>[.]))))))', '%', CHR(63)),
             CHR(18) || '#') AS M33,
           -- CHR(5): a table without any condition to another table
           REGEXP_REPLACE(LOCAL.M33, REPLACE('\x12(%=#(%<C>CROSS )%(%:(%:(%:[L]EFT|RIGHT|FULL)(%<L> )' ||
             '(%:[O]UTER )%|INNER )%)JOIN (%![\x15\x19])' ||
             '(%:(%:(%:[^()#@ ,]|\g<B>)*+ )*%[\x15\x19\x1D]*+' ||
             '(%:\g<N>[.])*+(%<T>\g<N>)(%:[{][^{}]*+[}])%+\x1E*+' ||
             '|[\x15\x19\x1D ]*+\g<B>\x1E*+(%= %[\x05\x12]%(%:[#,)@]' ||
             '|\z)))(%(<C>)(%= %(%:[\x05\x12]%[#,)]|\z))|(%:(%= %[@]ON )' ||
             '(%! %[@]ON \g<FO>)|(%= %[\x05\x12]%#\g<J>)' ||
             '(%!\g<NX>[@]ON (%:[^()#@]|\g<B>)*%[\x0F\x11])' ||
             '\g<NX>[@]ON ))(%(<L>)|(%!\g<A>#WHERE \g<FO>)' ||
             '(%!(%:[^()#,]++|\g<B>|#\g<J>)*%#(%:[I]NNER )%JOIN (%!\x15)' ||
             '(%:[^()#@,]++|\g<B>)*+[@]ON (%:[^()#@\x0E\x0F\x11]++|\g<B>' ||
             '|(%!\g<OT>)[\x0E\x0F\x11])*+\g<OT>)))(%(DEFINE)' ||
             '(%<N>["A-Z_][A-Z0-9_"]*+)(%<B>[(](%:[^()]++|\g<B>)*+[)])' ||
             '(%<J>(%:(%:[L]EFT|RIGHT|FULL) (%:[O]UTER )%|INNER ' ||
             '|CROSS )%JOIN )(%<A>(%:[^()#]++|\g<B>|#\g<J>)*+)' ||
             '(%<W>(%:[A]ND|BETWEEN|DISTINCT|ELSE|ESCAPE|EXISTS|IN|IS|JSON' ||
             '|LIKE|NOT|NULL|OR|REGEXP_LIKE|THEN|WHEN)(%![A-Z0-9_".])' ||
             '|\g<N>(%=[{(]))(%<NX>(%:[^()#@]++|\g<B>|#CROSS JOIN ' ||
             '|#(%!CROSS)\g<J>\g<NX>[@](%:[O]N|USING) (%:[^()#@]++' ||
             '|\g<B>)*+)*+)(%<X>(%<![A-Z0-9_".])(%:(%:\g<N>[.])%\k<T>[.]' ||
             '|(%!\g<W>)\g<N>(%![.{(])))(%<S>[^()#@,"A-Z_]|\g<N>|\g<B>)' ||
             '(%<R>[(](%!#)(%:\g<S>|,)*%(%:\g<X>|\g<R>))' ||
             '(%<OC>(%:[N]OT )%(%:\g<R>|[$]\g<S>*%(%:\g<X>|\g<R>)' ||
             '|(%:(%! AND | [$]OR )\g<S>)*%(%:\g<X>|\g<R>)))' ||
             '(%<OT>(%:\x0F|\x11(%!\x14)|\x0E(%=[[]*+ST_(%:[C]ONTAINS|CROSSES|EQUALS|INTERSECTS|OVERLAPS' ||
             '|TOUCHES|WITHIN)[{]))\g<OC>)' ||
             '(%<OE>(%:\x11(%!\x14)|(%<!\x13)[\x04\x0E\x0F])\g<OC>)' ||
             '(%<FO>(%:[^()#@\x04\x0E\x0F\x11]++|\g<B>|(%!\g<OE>)' ||
             '[\x04\x0E\x0F\x11])*+\g<OE>))', '%', CHR(63)),
             CHR(5)) AS M34,
           -- the same for FROM A, B WHERE ...
           REGEXP_REPLACE(LOCAL.M34, REPLACE('#(%=FROM (%:\g<E1>,)*+(%:(%=\g<EL>,(%:\g<E1>,)*+' ||
             '(%!\g<E1>))|(%!\g<E1>)\g<EL>,(%:\g<EL>,)*%(%!\g<E1>))' ||
             '(%:(%:(%:[^()#@ ,]|\g<B>)*+ )*%[\x15\x19\x1D]*+' ||
             '(%:\g<N>[.])*+(%<T>\g<N>)(%:[{][^{}]*+[}])%+\x1E*+' ||
             '|[\x15\x19\x1D ]*+\g<B>\x1E*+(%= %[\x05\x12]%(%:[#,)@]' ||
             '|\z)))(%= %[\x05\x12]%(%:,|[)]|#(%!\g<J>)|\z))' ||
             '(%!\g<A>#WHERE \g<WW>)(%=\g<WO2>))(%(DEFINE)' ||
             '(%<N>["A-Z_][A-Z0-9_"]*+)(%<B>[(](%:[^()]++|\g<B>)*+[)])' ||
             '(%<K>[][0-9.''e*+/|{}-]|\g<N>(%=[{])|NULL(%![A-Z0-9_.{(]))' ||
             '(%<Z>(%=[ )#@$,\x1D\x1E]|\z)(%! IS ))(%<J>(%:(%:[L]EFT' ||
             '|RIGHT|FULL) (%:[O]UTER )%|INNER |CROSS )%JOIN )' ||
             '(%<A>(%:[^()#]++|\g<B>|#\g<J>)*+)(%<W>(%:[A]ND|BETWEEN' ||
             '|DISTINCT|ELSE|ESCAPE|EXISTS|IN|IS|JSON|LIKE|NOT|NULL|OR' ||
             '|REGEXP_LIKE|THEN|WHEN)(%![A-Z0-9_".])|\g<N>(%=[{(]))' ||
             '(%<O>(%:\g<K>|(%:\g<N>[.])%\k<T>[.]\g<N>(%![.{(]))*+)' ||
             '(%<H>\x10[\x04\x0E]|[\x04\x0E](%:\g<O>=' ||
             '|[^ (),=]*+=\g<O>\g<Z>))(%<G>[$](%:[^()#$]' ||
             '|\g<B>)*%(%<!\x13)\x16\g<H>)' ||
             '(%<WW>(%:[^()#@$\x04\x0E\x10\x13]++|(%![(]\g<G>)\g<B>' ||
             '|\x13[\x10\x16]*+[\x04\x0E]|(%!\g<H>)[\x04\x0E\x10])*+' ||
             '(%:\g<H>|[(]%\g<G>))(%<X>(%<![A-Z0-9_".])' ||
             '(%:(%:\g<N>[.])%\k<T>[.]|(%!\g<W>)\g<N>(%![.{(])))' ||
             '(%<S>[^()#@,"A-Z_]|\g<N>|\g<B>)(%<R>[(](%!#)(%:\g<S>' ||
             '|,)*%(%:\g<X>|\g<R>))(%<OC>(%:[N]OT )%(%:\g<R>' ||
             '|[$]\g<S>*%(%:\g<X>|\g<R>)|(%:(%! AND | [$]OR )' ||
             '\g<S>)*%(%:\g<X>|\g<R>)))(%<OE>(%:\x11(%!\x14)|(%<!\x13)' ||
             '[\x04\x0E\x0F])\g<OC>)(%<FO>(%:[^()#@\x04\x0E\x0F\x11]++' ||
             '|\g<B>|(%!\g<OE>)[\x04\x0E\x0F\x11])*+\g<OE>)' ||
             '(%<EL>(%:[^()#,]++|\g<B>|#\g<J>)*+)(%<E1>\x15(%:[^()#,]++' ||
             '|\g<B>|#\g<J>\x15)*+(%= %[\x05\x12]%(%:,|[)]|#(%!\g<J>)' ||
             '|\z)))(%<WO2>\g<A>#WHERE \g<FO>))', '%', CHR(63)),
             CHR(18) || '#') AS M35,
           REGEXP_REPLACE(LOCAL.M35, REPLACE('#(%=FROM (%:\g<E1>,)*+(%:(%=\g<EL>,(%:\g<E1>,)*+' ||
             '(%!\g<E1>))|(%!\g<E1>)\g<EL>,(%:\g<EL>,)*%(%!\g<E1>))' ||
             '(%:(%:(%:[^()#@ ,]|\g<B>)*+ )*%[\x15\x19\x1D]*+' ||
             '(%:\g<N>[.])*+(%<T>\g<N>)(%:[{][^{}]*+[}])%+\x1E*+' ||
             '|[\x15\x19\x1D ]*+\g<B>\x1E*+(%= %[\x05\x12]%(%:[#,)@]' ||
             '|\z)))(%= %[\x05\x12]%(%:,|[)]|#(%!\g<J>)|\z))' ||
             '(%!\g<A>#WHERE \g<WW>)(%!\g<WO2>))(%(DEFINE)' ||
             '(%<N>["A-Z_][A-Z0-9_"]*+)(%<B>[(](%:[^()]++|\g<B>)*+[)])' ||
             '(%<K>[][0-9.''e*+/|{}-]|\g<N>(%=[{])|NULL(%![A-Z0-9_.{(]))' ||
             '(%<Z>(%=[ )#@$,\x1D\x1E]|\z)(%! IS ))(%<J>(%:(%:[L]EFT' ||
             '|RIGHT|FULL) (%:[O]UTER )%|INNER |CROSS )%JOIN )' ||
             '(%<A>(%:[^()#]++|\g<B>|#\g<J>)*+)(%<W>(%:[A]ND|BETWEEN' ||
             '|DISTINCT|ELSE|ESCAPE|EXISTS|IN|IS|JSON|LIKE|NOT|NULL|OR' ||
             '|REGEXP_LIKE|THEN|WHEN)(%![A-Z0-9_".])|\g<N>(%=[{(]))' ||
             '(%<O>(%:\g<K>|(%:\g<N>[.])%\k<T>[.]\g<N>(%![.{(]))*+)' ||
             '(%<H>\x10[\x04\x0E]|[\x04\x0E](%:\g<O>=' ||
             '|[^ (),=]*+=\g<O>\g<Z>))(%<G>[$](%:[^()#$]' ||
             '|\g<B>)*%(%<!\x13)\x16\g<H>)' ||
             '(%<WW>(%:[^()#@$\x04\x0E\x10\x13]++|(%![(]\g<G>)\g<B>' ||
             '|\x13[\x10\x16]*+[\x04\x0E]|(%!\g<H>)[\x04\x0E\x10])*+' ||
             '(%:\g<H>|[(]%\g<G>))(%<X>(%<![A-Z0-9_".])' ||
             '(%:(%:\g<N>[.])%\k<T>[.]|(%!\g<W>)\g<N>(%![.{(])))' ||
             '(%<S>[^()#@,"A-Z_]|\g<N>|\g<B>)(%<R>[(](%!#)(%:\g<S>' ||
             '|,)*%(%:\g<X>|\g<R>))(%<OC>(%:[N]OT )%(%:\g<R>' ||
             '|[$]\g<S>*%(%:\g<X>|\g<R>)|(%:(%! AND | [$]OR )' ||
             '\g<S>)*%(%:\g<X>|\g<R>)))(%<OE>(%:\x11(%!\x14)|(%<!\x13)' ||
             '[\x04\x0E\x0F])\g<OC>)(%<FO>(%:[^()#@\x04\x0E\x0F\x11]++' ||
             '|\g<B>|(%!\g<OE>)[\x04\x0E\x0F\x11])*+\g<OE>)' ||
             '(%<EL>(%:[^()#,]++|\g<B>|#\g<J>)*+)(%<E1>\x15(%:[^()#,]++' ||
             '|\g<B>|#\g<J>\x15)*+(%= %[\x05\x12]%(%:,|[)]|#(%!\g<J>)' ||
             '|\z)))(%<WO2>\g<A>#WHERE \g<FO>))', '%', CHR(63)),
             CHR(5) || '#') AS M36,
           -- the first table of a FROM list has no equality to another table,
           -- although all others have one: FROM G CROSS JOIN A CROSS JOIN B
           -- WHERE A.X = B.X
           '(%<![\x05\x12])#(%=FROM (%!(%:[^()#\x05\x12]++|\g<B>' ||
           '|#\g<J>)*+[\x05\x12])(%=(%!\x1D*+\x15)\g<R3>{2}|\x1D*+' ||
           '\x15\g<R3>{3})(%:(%:[^()#,]++|\g<B>|#\g<J>)*+,)*%(%:\x1D*+' ||
           '\x15(%:[^()#,]++|\g<B>)*+#\g<J>)*+(%!\x1D*+\x15)' ||
           '(%:(%:[^()#@ ,]|\g<B>)*+ )*%[\x19\x1D]*+(%:\g<N>[.])*+' ||
           '(%<T>\g<N>)(%:[{][^{}]*+[}])%+\x1E*+' ||
           '(%= %(%:[@]ON (%:[^()#@,]++|\g<B>)*+)*+#\g<J>)' ||
           '(%!(%:[^()#@]++|\g<B>|#\g<J>|[@]ON )*+[@]USING)' ||
           '(%!(%:[^()#\x04\x0E\x10\x14]++|\g<B>|#\g<J>|(%!\g<HO>)' ||
           '[\x04\x0E\x10\x14])*+\g<HO>)(%!\g<A>#WHERE \g<WW>)' AS FREE_TABLE,
           '(%(DEFINE)(%<N>["A-Z_][A-Z0-9_"]*+)(%<B>[(](%:[^()]++' ||
           '|\g<B>)*+[)])(%<K>[][0-9.''e*+/|{}-]|\g<N>(%=[{])' ||
           '|NULL(%![A-Z0-9_.{(]))(%<Z>(%=[ )#@$,\x1D\x1E]|\z)(%! IS ))' ||
           '(%<J>(%:(%:[L]EFT|RIGHT|FULL) (%:[O]UTER )%|INNER ' ||
           '|CROSS )%JOIN )(%<A>(%:[^()#]++|\g<B>|#\g<J>)*+)' ||
           '(%<R3>(%:[^()#,]++|\g<B>|(%:#\g<J>|,)\x1D*+\x15)*+(%:#\g<J>' ||
           '|,)(%!\x1D*+\x15))(%<O>(%:\g<K>' ||
           '|(%:\g<N>[.])%\k<T>[.]\g<N>(%![.{(]))*+)(%<H>\x10[\x04\x0E]' ||
           '|[\x04\x0E](%:\g<O>=|[^ (),=]*+=\g<O>\g<Z>))(%<HO>\g<H>' ||
           '|\x0E[[]*+ST_(%:[C]ONTAINS|CROSSES|EQUALS|INTERSECTS' ||
           '|OVERLAPS|TOUCHES|WITHIN)[{][^ ]*%[\x06\x0B]\k<T>[.]' ||
           '|\x14[(]%[$][^)#@]*%(%:\x10|(%<![A-Z0-9_"])\k<T>[.]))' ||
           '(%<G>[$](%:[^()#$]|\g<B>)*%(%<!\x13)\x16\g<H>)' ||
           '(%<WW>(%:[^()#@$\x04\x0E\x10\x13]++|(%![(]\g<G>)\g<B>' ||
           '|\x13[\x10\x16]*+[\x04\x0E]|(%!\g<H>)[\x04\x0E\x10])*+' ||
           '(%:\g<H>|[(]%\g<G>))' AS FREE_DEFINE,
           REGEXP_REPLACE(REGEXP_REPLACE(LOCAL.M36, REPLACE(LOCAL.FREE_TABLE ||
             '(%:\g<FL>|\g<A>#WHERE \g<FO>))' || LOCAL.FREE_DEFINE ||
             '(%<W>(%:[A]ND|BETWEEN|DISTINCT|ELSE|ESCAPE|EXISTS|IN|IS' ||
             '|JSON|LIKE|NOT|NULL|OR|REGEXP_LIKE|THEN|WHEN)' ||
             '(%![A-Z0-9_".])|\g<N>(%=[{(]))(%<X>(%<![A-Z0-9_".])' ||
             '(%:(%:\g<N>[.])%\k<T>[.]|(%!\g<W>)\g<N>(%![.{(])))' ||
             '(%<S>[^()#@,"A-Z_]|\g<N>|\g<B>)(%<R>[(](%!#)(%:\g<S>' ||
             '|,)*%(%:\g<X>|\g<R>))(%<OC>(%:[N]OT )%(%:\g<R>' ||
             '|[$]\g<S>*%(%:\g<X>|\g<R>)|(%:(%! AND | [$]OR )' ||
             '\g<S>)*%(%:\g<X>|\g<R>)))(%<OE>(%:\x11(%!\x14)|(%<!\x13)' ||
             '[\x04\x0E\x0F])\g<OC>)(%<FO>(%:[^()#@\x04\x0E\x0F\x11]++' ||
             '|\g<B>|(%!\g<OE>)[\x04\x0E\x0F\x11])*+\g<OE>)' ||
             '(%<FL>(%:[^()#\x04\x0E\x0F\x11]++|\g<B>|#\g<J>|(%!\g<OE>)' ||
             '[\x04\x0E\x0F\x11])*+\g<OE>))',
             '%', CHR(63)), CHR(18) || '#'), REPLACE(LOCAL.FREE_TABLE || ')' ||
             LOCAL.FREE_DEFINE || ')', '%', CHR(63)), CHR(5) || '#') AS M37,
           -- EXISTS (SELECT ... WHERE B.X > A.X)
           REGEXP_REPLACE(LOCAL.M37, REPLACE('\bEXISTS(%= \x02%+[(]++#SELECT (%:[^()#]++' ||
             '|\g<B>)*+#FROM (%!\x15)(%:(%:[^()#@ ,]' ||
             '|\g<B>)*+ )*%[\x15\x19\x1D]*+(%:\g<N>[.])*+(%<T>\g<N>)' ||
             '(%:[{][^{}]*+[}])%+\x1E*+ #WHERE (%!\g<WX>)' ||
             '(%:[^()#\x0E\x0F\x11]++|\g<B>|(%!\g<OT>)[\x0E\x0F\x11])*+' ||
             '\g<OT>)(%(DEFINE)(%<N>["A-Z_][A-Z0-9_"]*+)' ||
             '(%<B>[(](%:[^()]++|\g<B>)*+[)])(%<K>[][0-9.''e*+/|{}-]' ||
             '|\g<N>(%=[{])|NULL(%![A-Z0-9_.{(]))' ||
             '(%<Z>(%=[ )#@$,\x1D\x1E]|\z)(%! IS ))(%<W>(%:[A]ND|BETWEEN' ||
             '|DISTINCT|ELSE|ESCAPE|EXISTS|IN|IS|JSON|LIKE|NOT|NULL|OR' ||
             '|REGEXP_LIKE|THEN|WHEN)(%![A-Z0-9_".])|\g<N>(%=[{(]))' ||
             '(%<O>(%:\g<K>|(%:\g<N>[.])%\k<T>[.]\g<N>(%![.{(]))*+)' ||
             '(%<H>\x10[\x04\x0E]|[\x04\x0E](%:\g<O>=' ||
             '|[^ (),=]*+=\g<O>\g<Z>))(%<WX>(%:[^()#@$\x04\x0E\x10]++' ||
             '|(%![(]%[$][^#]*%\x16)\g<B>|(%!\g<H>)[\x04\x0E\x10])*+' ||
             '(%:\g<H>|[(]%[$](%:[^()#$]|\g<B>)*%\x16\g<H>))' ||
             '(%<X>(%<![A-Z0-9_".])(%:(%:\g<N>[.])%\k<T>[.]|(%!\g<W>)' ||
             '\g<N>(%![.{(])))(%<S>[^()#@,"A-Z_]|\g<N>|\g<B>)' ||
             '(%<R>[(](%!#)(%:\g<S>|,)*%(%:\g<X>|\g<R>))' ||
             '(%<OC>(%:[N]OT )%(%:\g<R>|[$]\g<S>*%(%:\g<X>|\g<R>)' ||
             '|(%:(%! AND | [$]OR )\g<S>)*%(%:\g<X>|\g<R>)))' ||
             '(%<OT>(%:\x0F|\x11(%!\x14)|\x0E(%=[[]*+ST_(%:[C]ONTAINS|CROSSES|EQUALS|INTERSECTS|OVERLAPS' ||
             '|TOUCHES|WITHIN)[{]))\g<OC>))', '%', CHR(63)),
             CHR(18) || 'EXISTS') AS M38,
           -- CHR(7) at the end: the text was cut, so the last SELECT and the ones
           -- around it are not complete. Nothing is said about their joins
           REGEXP_REPLACE(REVERSE(LOCAL.M38), REPLACE('((%:\A\x07|\G(%!\A))(%:[^()#\x05\x12]++|\g<RB>' ||
             '|(%<!TCELES)#|(%<=TCELES)#(%:[^()]++|\g<RB>)*+[(]|[(])*+)' ||
             '[\x05\x12](%(DEFINE)(%<RB>[)](%:[^()]++|\g<RB>)*+[(]))', '%', CHR(63)),
             '\1') AS M39,
           -- CHR(4): only if the condition can be used for the join
           REGEXP_REPLACE(LOCAL.M39, REPLACE('(%<![^ ()\x1E@#,$])(%![^ (),\x04]*+' ||
             '\x04(%:\x10(%:[^()#@$]++|\g<RB>)*+(%<=NO)[@]|(%:[^()#@$]++' ||
             '|\g<RB>)*+(%<=NO)[@] (%:\x1E|(%:[^()#@]++|\g<RB>)*+(%<=NO)' ||
             '[@])|(%:[^()#@\x14]++|\g<RB>|[(])*+\x14)|(%=[^ (),\x04]*+' ||
             '\x04(%:[^()#@$]++|\g<RB>)*+(%<=NO)[@] (%:[}][^{}]*+[{])%+' ||
             '(%<T>[A-Z0-9_"]++))(%:(%=[^ ()=]*%[.]\k<T>(%![A-Z0-9_"]))' ||
             '(%:[^ ()=.\x04]++|[.](%:\k<T>(%:[.][A-Z0-9_"]++)%+' ||
             '(%![A-Z0-9_".])|[0-9]*+(%![A-Z0-9_"])))*+=[^ ()=\x04]*+' ||
             '|[^ ()=\x04]*+=(%=[^ ()=]*%[.]\k<T>(%![A-Z0-9_"]))' ||
             '(%:[^ ()=.\x04]++|[.](%:\k<T>(%:[.][A-Z0-9_"]++)%+' ||
             '(%![A-Z0-9_".])|[0-9]*+(%![A-Z0-9_"])))*+)\x04)' ||
             '(%:(%![^ (),\x04]*+\x04(%!\x10)' ||
             '(%:\x16(%:\x13(%=(%:[^()#@]++|\g<RB>|[(])*+' ||
             '(%<=EREHW)# (%:[^()#]++|\g<RB>|(%<=NIOJ|RENNI|TFEL|THGIR' ||
             '|LLUF|SSORC)#)*+(%<=MORF)# (%:[^()#]++|\g<RB>)*+' ||
             '(%<=TCELES)#[(]++\x02%+ %(%:[N]I|STSIXE)\b)|(%!\x13))' ||
             '(%:[^()#@]++|\g<RB>|[(])*+(%<=EREHW)#' ||
             '|(%:\x13(%=(%:[^()#@]++|\g<RB>|[(])*+' ||
             '(%<=EREHW)# (%:[^()#]++|\g<RB>|(%<=NIOJ|RENNI|TFEL|THGIR' ||
             '|LLUF|SSORC)#)*+(%<=MORF)# (%:[^()#]++|\g<RB>)*+' ||
             '(%<=TCELES)#[(]++\x02%+ %(%:[N]I|STSIXE)\b)|(%!\x13))' ||
             '(%:[^()#@$]++|\g<RB>)*+(%<=EREHW)#)(%! (%:[^()#]|\g<RB>' ||
             '|(%<=NIOJ|RENNI|TFEL|THGIR|LLUF|SSORC)#)*%(%<=THGIR' ||
             '|LLUF)#))|(%=[^ ()\x04]*%[.](%<Q>[A-Z0-9_"]++' ||
             '(%:[.][A-Z0-9_"]++)%+)(%<=[A-Z_"])(%![A-Z0-9_".])' ||
             '[^ (),\x04]*+\x04(%:[^()#@]++|\g<RB>|[(])*+' ||
             '(%<=EREHW)# (%:[^()#]|\g<RB>|(%<=NIOJ|RENNI|TFEL|THGIR' ||
             '|LLUF|SSORC)#)*%(%<=[#@] |[,{\x1E])\k<Q>(%![A-Z0-9_"])' ||
             '(%:(%:[^()#\x1D\x1E]++|\g<RB>|\g<RG>|(%<=NIOJ|RENNI|TFEL' ||
             '|THGIR|LLUF|SSORC)#)*+\x1D)*%(%:[^()#@]++|\g<RB>)*+' ||
             '(%<=NIOJ TFEL|NIOJ LLUF|RETUO TFEL|RETUO LLUF)#))' ||
             '(%<R>[^ (),\x04]*+)\x04(%(DEFINE)(%<RG>\x1E(%:[^()' ||
             '\x1D\x1E]++|\g<RB>|\g<RG>)*+\x1D))(%(DEFINE)' ||
             '(%<RB>[)](%:[^()]++|\g<RB>)*+[(]))', '%', CHR(63)),
             '\3') AS M40,
           -- CHR(23): a scalar subselect that depends on the outer query
           REGEXP_REPLACE(REVERSE(LOCAL.M40), REPLACE('(%<=[-*+/|=<>~\x02\x1CA-Z0-9_"[$]|[A-Z0-9_"][(]' ||
             '|\b(%:[W]HERE) |\b(%:[H]AVING) |\b(%:[A]ND|NOT) |\b(%:[B]Y' ||
             '|ON|OR) |\b(%:[B]ETWEEN|QUALIFY) |\b(%:[E]LSE|LIKE|THEN' ||
             '|WHEN) |\b(%:[W]HERE) [$\x04\x0E-\x11\x1D]' ||
             '|\b(%:[H]AVING) [$\x04\x0E-\x11\x1D]|\b(%:[A]ND' ||
             '|NOT) [$\x04\x0E-\x11\x1D]|\b(%:[B]Y|ON' ||
             '|OR) [$\x04\x0E-\x11\x1D]|\b(%:[B]ETWEEN' ||
             '|QUALIFY) [$\x04\x0E-\x11\x1D]|\b(%:[E]LSE|LIKE|THEN' ||
             '|WHEN) [$\x04\x0E-\x11\x1D])[(](%=#SELECT (%:[^()#]++' ||
             '|\g<B>)*+#FROM (%:\g<A>#WHERE (%:[^()#\x10\x13]++|\g<B>' ||
             '|\x10|\x13(%=\x0F)|(%<!NOT )[(](%!#))*%(%:\x13(%!\x0F)' ||
             '|\x10(%=[^ ()]*%\bLOCAL__))|(%:[^()#@,]++' ||
             '|\g<B>)*+#WHERE (%:[^()#\x10]++|\g<B>|(%<!NOT )' ||
             '[(](%!#))*%\x10))(%(DEFINE)(%<B>[(](%:[^()]++|\g<B>)*+[)])' ||
             '(%<J>(%:(%:[L]EFT|RIGHT|FULL) (%:[O]UTER )%|INNER ' ||
             '|CROSS )%JOIN )(%<A>(%:[^()#]++|\g<B>|#\g<J>)*+))', '%', CHR(63)),
             CHR(23) || '(') AS M41,
           -- CHR(3): function or calculation compared with a constant, in WHERE
           -- and in the ON of an inner join. X * 100 + Y and X || Y count, but
           -- not X - Y or X * Y
           REGEXP_REPLACE(LOCAL.M41, REPLACE('([ ($\x1C\x1D](%<!NOT |LIKE |TWEEN )[\x10\x11]%+)' ||
             '(%!(%>[^ ()#@$~]*%(%: BETWEEN [^ ()#@$~]*%)%(%<![A-Z0-9_".]' ||
             ')(%<T>\g<P>))[^ ()#@$~]*%(%<![A-Z0-9_".])(%!\k<T>)\g<P>)' ||
             '(%=(%:\g<F2>(%:(%:[<>]=%|=| LIKE )\g<F3>' ||
             '| BETWEEN \g<F3>~\g<F3>| IN [(][^()"A-Z_#]*+[)])' ||
             '|\g<F3>(%:(%:[<>]=%|=)\g<F2>| BETWEEN (%:\g<F2>~(%:\g<F2>' ||
             '|\g<F4>)|\g<F4>~\g<F2>)))(%:[ )#@$,\x1E]|\z))(%(DEFINE)' ||
             '(%<N>["A-Z_][A-Z0-9_"]*+)(%<P>(%:\g<N>[.])++)' ||
             '(%<F1>-%["A-Z_][A-Z0-9_".]*+(%:[{][^{}\x06]*+[}])%+)' ||
             '(%<F0>[-+]%(%:[0-9e.]++|''''))(%<F2>(%![[]*+' ||
             '["A-Z_][A-Z0-9_".]*+[]]*+(%:[ <>=~)$#@,\x1E]|\z))(%:[[]*+' ||
             '\g<F0>[]]*+[*][[]*+\g<F1>[]]*+[+][[]*+\g<F1>[]]*+|(%:[[]*+' ||
             '\g<F0>[]]*+[-*+/|]++)*+[[]*+\g<F1>[]]*+)(%:[*][[]*+' ||
             '\g<F0>[]]*+[+][[]*+\g<F1>[]]*+|[+][[]*+\g<F1>[]]*+[*][[]*+' ||
             '\g<F0>[]]*+|[|][|][[]*+\g<F1>[]]*+|[-*+/|]++[[]*+' ||
             '\g<F0>[]]*+)*+[]]*+)(%<F3>[][*+/|''0-9e.-]++(%![A-Z_({#]))' ||
             '(%<F4>[[]*+["A-Z_][A-Z0-9_".]*+[]]*+))', '%', CHR(63)),
             '\1' || CHR(3)) AS M42,
           -- CHR(24): not a problem, for example in the ON of an outer join,
           -- DISTINCT or ORDER BY inside IN (SELECT ...), ROWNUM in a SELECT list
           REGEXP_REPLACE(REVERSE(LOCAL.M42), REPLACE('(%:\x03(%!(%:[^()#@]++|\g<RB>|[(](%! TON\b))*+' ||
             '(%:(%<=EREHW)#|(%<=\x1C NO)[@]))' ||
             '|TCNITSID(%= TCELES#\g<IE>)' ||
             '|(%:[E]SLAF_)%+YB[_ ]REDRO(%=#\g<IE>)' ||
             '|\bMUNWOR\b(%=(%:[^()#]++|\g<RB>|[(])*+(%<=TCELES)#))' ||
             '(%(DEFINE)(%<IE>(%:[^()]++|\g<RB>)*+[(]\x17%+' ||
             '\x02%+ %(%:(%:[N]I|STSIXE)\b|(%=[(]|(%:[L]LA_NOINU|NOINU' ||
             '|SUNIM|TPECXE|TCESRETNI)#)\g<IE>)))(%(DEFINE)' ||
             '(%<RB>[)](%:[^()]++|\g<RB>)*+[(]))', '%', CHR(63)),
             '\0' || CHR(24)) AS M43,
           REPLACE(REVERSE(LOCAL.M43), '~', ' AND ') AS M44
    FROM MARKED)
  GROUP BY VIEW_SCHEMA, VIEW_NAME
),
-- Step 7: the rules, one block per rule and easy to extend.
-- Rules with T search in the cleaned text, rules with S in the short text.
-- The markers, for example CHR(4) and CHR(5), come from step 5 and 6.
RULES AS (
  SELECT * FROM (VALUES
  ('1 CRITICAL', 'ORDER BY', 'S',
   '(%<!\x18)\bORDER BY\b',
   'An ORDER BY does not belong in a view. Usually the rows are sorted and written to TEMP DB RAM in every query, before joins can filter them. Even then, a query on the view can return the rows in another order.',
   'Remove the ORDER BY and sort only in the final query. If the order was intended, for example for a report or an export, add the ORDER BY there. Also check what relies on the order, for example LIMIT, ROWNUM or ROW_NUMBER.'),
  ('1 CRITICAL', 'ORDER BY FALSE', 'S',
   '(%<!\x18)\bORDER_BY_FALSE\b',
   'Old trick that usually forces Exasol to write the result to TEMP DB RAM in every query, before joins can filter it.',
   'Remove ORDER BY FALSE and compare run time and TEMP DB RAM. Keep it only if a test proves that it helps.'),
  ('1 CRITICAL', 'JOIN WITHOUT EQUALITY', 'S',
   '\x12',
   'Exasol cannot use an index for this join. It compares every row with every row of the other table (nested loop join). Typical reasons are OR or a range in the join condition.',
   'Join on A.X = B.Y. If all OR branches contain the same equality, write it once before the OR. For an OR between two keys, test UNION ALL (inner join) or one EXISTS per key, see README. For a period table, test one row per period and day and a join with =. Acceptable if one side has very few rows.'),
  ('2 HIGH', 'JOIN ON EXPRESSION', 'S',
   '\x04',
   'Exasol usually cannot use the normal index of the converted column. Then it can read a large table completely or build an expression index again in every query, even if the join also contains a plain equality.',
   'Store the converted value as a column and join plain columns with the same data type. In a LEFT JOIN, try to move a calculation to the first table: B.D = ADD_DAYS(A.D, -1) instead of ADD_DAYS(B.D, 1) = A.D. Remove NVL if the column can never be NULL. Often no problem if only a small table is converted.'),
  ('2 HIGH', 'CORRELATED SUBSELECT', 'S',
   '\x17[(]',
   'The inner table is read and grouped for all keys in every query, even if only one row is needed. In the SELECT list this happens only if the column is used. A COUNT in WHERE can lead to a nested loop join.',
   'Store the value, or a flag for the latest row, during the load. Or test a LEFT JOIN, to the table if the inner key is unique, otherwise to a grouped subselect (COUNT then needs NVL). In WHERE, test EXISTS instead of COUNT(*) > 0.'),
  ('2 HIGH', 'ANALYTIC FUNCTION', 'T',
   '(\b[A-Z0-9_]++[(]([^()]++|([(]([^()]++|\g<-2>)*+[)]))*+[)] *((IGNORE|RESPECT) NULLS *|WITHIN GROUP *[(]([^()]++|([(]([^()]++|\g<-2>)*+[)]))*+[)] *){0,1}){0,1}\bOVER\b',
   'If the function is used, all rows are written to TEMP DB RAM before joins can filter them. Only filters on the PARTITION BY columns can be applied before. QUALIFY always uses the function.',
   'Calculate the value during the load and store it, for example a flag for the latest version. Or use the function in the final query. Filtering before the function can change its result.'),
  ('2 HIGH', 'SELECT DISTINCT', 'S',
   '\bSELECT DISTINCT\b',
   'The rows are read and grouped before joins can filter them. DISTINCT can also hide a join that creates duplicates.',
   'Remove DISTINCT if the rows are already unique. If a join creates the duplicates, correct the join or use EXISTS, and check the number of rows. A list of values from a large table can be stored during the load.'),
  ('2 HIGH', 'UNION INSTEAD OF UNION ALL', 'S',
   '\bUNION\b',
   'UNION removes all duplicate rows, also inside one branch. For this, the rows of all branches are compared with each other before joins can filter them.',
   'Use UNION ALL if there cannot be any duplicates, not even inside one branch. If duplicates do not matter, compare the run time of both forms.'),
  ('2 HIGH', 'INTERSECT OR MINUS OR EXCEPT', 'S',
   '\b(INTERSECT|MINUS|EXCEPT)\b',
   'Both sides are compared before joins can filter them. Usually at least the second side is read completely.',
   'Test EXISTS or NOT EXISTS. This is often faster if most rows are different, but slower with only a few different values. Check the result for NULL values and duplicates.'),
  ('2 HIGH', 'LIMIT OR ROWNUM', 'S',
   '(%<!\bREJECT |\bR_ECT )\bLIMIT [(+]*[0-9]|(%<!\x18)\bROWNUM\b',
   'Usually the rows are limited first, and filters and joins of the query are applied afterwards. The query can return unexpected rows. With ORDER BY, the rows are also sorted in every query.',
   'Move LIMIT or ROWNUM into the final query, unless the view must return exactly these rows.'),
  ('2 HIGH', 'FULL OUTER JOIN', 'S',
   '\bFULL (OUTER ){0,1}JOIN\b',
   'Filters of the query are usually applied only after the join, so both tables are read and joined completely.',
   'Use LEFT JOIN if rows that exist only in the second table are not needed. Or filter both tables inside the view before the join.'),
  ('2 HIGH', 'IMPORT', 'S',
   '[(]IMPORT\b',
   'Every query that uses the view loads the external data again.',
   'Load the data into a table on a schedule and read this table in the view.'),
  ('3 CHECK', 'MORE THAN 4 UNION ALL BRANCHES', 'S',
   '(%<=[(]|\bAS |[)] )(%<K>[\x15\x1D]*+#SELECT (%:[^()#]++|\g<C>)*+' ||
   '(%:#FROM DUAL\b[^()#,]*+(%:#WHERE (%:[^()#]++|\g<C>)*+)%+)%+' ||
   '\x1E*+ %+)' ||
   '(%:#UNION_ALL \g<K>)++(%=[)]|#ORDER|#LIMIT|\z)(*SKIP)(*F)' ||
   '|\bUNION_ALL\b(%=(%:(%:[^()#]++|\g<B>|#(%!UNION|MINUS' ||
   '|EXCEPT))*+#UNION_ALL\b){3}(%:[^()#]++|\g<B>|#(%!UNION|MINUS' ||
   '|EXCEPT))*+(%:[)]|\z))' ||
   '(%(DEFINE)(%<B>[(](%:[^()]++|\g<B>)*+[)])(%<C>[(](%:[^()#]++' ||
   '|\g<C>)*+[)]))',
   'Exasol can move a join into the branches only up to 4 branches. With more branches, the rows are written to TEMP DB RAM before the join can filter them (filters on columns of the view are applied earlier). Exception: all branches are SELECT * without WHERE from tables with the same structure.',
   'If joins to this view are slow, test it: combine branches that read the same table (the number of rows must stay the same) or store the result in a table. A complete read can become slower.'),
  ('3 CHECK', 'CROSS JOIN', 'S',
   '\x05',
   'There is no condition between these tables, subselects or WITH parts, so every row of one is combined with every row of the other.',
   'Fine if one side returns a single row or if all combinations are needed. Otherwise add a join condition.'),
  ('3 CHECK', 'JOIN WITH USING', 'S',
   '\bUSING\b',
   'A filter or join on the common column is applied only after the join. With several joins, run time and memory can grow very fast, up to a nested loop join.',
   'Write ON A.X = B.X, and in the SELECT list A.X instead of X (B.X for RIGHT JOIN, NVL(A.X, B.X) for FULL JOIN). Instead of SELECT *, list the columns.'),
  ('3 CHECK', 'FUNCTION ON FILTER COLUMN', 'S',
   '(%<!\x18)\x03',
   'Exasol has to calculate the function before it can compare. Often it cannot use partitions, zone maps or an index to skip rows.',
   'Compare the plain column, for example D >= first day AND D < next day instead of TO_CHAR(D) = day, or YEAR_NO = 2026 AND MONTH_NO = 1 instead of YEAR_NO * 100 + MONTH_NO = 202601. Or store the converted value during the load.'),
  ('3 CHECK', 'LARGE OR INEXACT DATA TYPE', 'T',
   '\bHASH[A-Z]*_[A-Z0-9]+([(]([^()]++|\g<-2>)*+[)])(*SKIP)(*F)' ||
   '|\b(DOUBLE|FLOAT|REAL|BIGINT|CLOB|LONG VARCHAR|NUMBER(%![(])|CHAR(ACTER){0,1} LARGE OBJECT)\b(%![.({])' ||
   '|\b(N{0,1}VARCHAR2{0,1}|CLOB|CHAR(ACTER){0,1} (VARYING|LARGE OBJECT))[(]2000000( CHAR| BYTE){0,1}[)]' ||
   '|\b(DECIMAL|DEC|NUMBER|NUMERIC)[(](19|[23][0-9])[,)]',
   'In Exasol, NUMBER without digits is DOUBLE, and BIGINT is DECIMAL(36,0). DOUBLE cannot store values like 0.1 exactly and is often slower than DECIMAL. Very long types can make GROUP BY slower. A CAST in the SELECT list can also prevent the index for joins on this column.',
   'Use DECIMAL with up to 18 digits and the shortest VARCHAR, if all values fit.'),
  ('3 CHECK', 'VIEW NOT CHECKED COMPLETELY', 'S',
   '\x07',
   'The view is extremely long, or one SELECT has more than 1000 tables or 5000 join conditions. Only the first part was checked, the rest can contain more findings.',
   'Check the rest of the view manually or split the view.')
  ) AS R(SEVERITY, FINDING, TXT_KIND, PATTERN, WHY_IT_IS_SLOW, SOLUTION)
),
-- Step 8: put CHR(1) in front of every place and count the places
HITS AS (
  SELECT R.SEVERITY, J.VIEW_SCHEMA, J.VIEW_NAME, J.SCOPE_SCHEMA,
         J.TEXT_NAME, J.NO_SCHEMA, R.FINDING,
         R.WHY_IT_IS_SLOW, R.SOLUTION,
         REGEXP_REPLACE(CASE R.TXT_KIND WHEN 'T' THEN J.TXT
           ELSE J.MARKED_TXT END, '(' || REPLACE(R.PATTERN, '%', CHR(63)) || ')',
           CHR(1) || '\1') AS MARKED_TXT
  FROM JUDGED J
  CROSS JOIN RULES R
),
COUNTED AS (
  SELECT SEVERITY, VIEW_SCHEMA, VIEW_NAME, FINDING, WHY_IT_IS_SLOW, SOLUTION,
         MAX(SCOPE_SCHEMA) AS SCOPE_SCHEMA, MAX(TEXT_NAME) AS TEXT_NAME,
         MAX(NO_SCHEMA) AS NO_SCHEMA, MAX(MARKED_TXT) AS TXT,
         MAX(LENGTH(MARKED_TXT) - LENGTH(REPLACE(MARKED_TXT, CHR(1), '')))
           AS PLACES
  FROM HITS
  WHERE INSTR(MARKED_TXT, CHR(1)) > 0
  GROUP BY SEVERITY, VIEW_SCHEMA, VIEW_NAME, FINDING, WHY_IT_IS_SLOW, SOLUTION
),
-- Step 9: one row per place, at most 1000 per view and finding. The markers
-- are removed from the found text, and subselects in FROM become (...)
PLACES AS (
  SELECT C.SEVERITY, C.VIEW_SCHEMA, C.VIEW_NAME, C.FINDING, N.NR, C.PLACES,
         C.WHY_IT_IS_SLOW, C.SOLUTION,
         CASE WHEN RIGHT(C.TEXT_NAME, 1) = CHR(1) AND C.NO_SCHEMA IS NOT NULL
           THEN 'every table without a schema'
           ELSE LEFT(C.NO_SCHEMA, 320) END AS NO_SCHEMA,
         -- the correct start of the statement, and the schema of the tables
         'CREATE OR REPLACE VIEW "' || REPLACE(C.VIEW_SCHEMA, '"', '""') ||
           '"."' || REPLACE(C.VIEW_NAME, '"', '""') || '"' AS NEW_START,
         '"' || REPLACE(C.SCOPE_SCHEMA, '"', '""') || '".' AS NEW_SCHEMA,
         -- schema and name of the view as written in the text
         LEFT(C.TEXT_NAME, INSTR(C.TEXT_NAME, CHR(1)) - 1) AS OLD_SCHEMA,
         REPLACE(SUBSTR(C.TEXT_NAME, INSTR(C.TEXT_NAME, CHR(1)) + 1), CHR(1),
           '') AS OLD_NAME,
         CASE WHEN INSTR(C.TEXT_NAME, CHR(1)) > 0 THEN
           CASE WHEN (LOCAL.OLD_SCHEMA IS NULL OR UPPER(LOCAL.OLD_SCHEMA) =
               C.VIEW_SCHEMA OR LOCAL.OLD_SCHEMA IN ('[' || C.VIEW_SCHEMA || ']',
               '"' || REPLACE(C.VIEW_SCHEMA, '"', '""') || '"'))
             AND (UPPER(LOCAL.OLD_NAME) = C.VIEW_NAME
               OR LOCAL.OLD_NAME IN ('[' || C.VIEW_NAME || ']',
               '"' || REPLACE(C.VIEW_NAME, '"', '""') || '"'))
             THEN 'SAME' ELSE 'OLD' END END AS NAME_STATE,
         TRANSLATE(REPLACE(SUBSTR(C.TXT, INSTR(C.TXT, CHR(1), 1, N.NR) + 1,
           4000), '{}', '(...)'), '{}[]#~' || CHR(29) || CHR(30) || CHR(11),
           '()()  (),') AS F1,
         REPLACE(REPLACE(REGEXP_REPLACE(REGEXP_REPLACE(LOCAL.F1,
           '[$@`\x01-\x1F]', ''),
           '\b(ORDER)_(BY)_(FALSE)\b|\b(UNION)_(ALL)\b|\bJOIN_(WHERE)\b',
           '\1\4 \2\5 \3\6'), '"_', '"'), 'LOCAL__', 'LOCAL.') AS F2,
         REGEXP_REPLACE(LOCAL.F2, REPLACE(
           '(%<=FROM |JOIN |,)[(] *SELECT\b([^()]++|([(]([^()]++|\g<-2>)*+[)]))*+[)]',
           '%', CHR(63)), '(...)') AS F3,
         REGEXP_REPLACE(REGEXP_REPLACE(LOCAL.F3, '([)])(["A-Z_])| +', '\1 \2'),
           '([(]) | ([),])', '\1\2') AS F4
  FROM COUNTED C
  JOIN (SELECT LEVEL AS NR FROM SYS.DUAL CONNECT BY LEVEL <= 1000) N
    ON N.NR <= C.PLACES
),
-- Step 10: how many other views use a view, only from the texts: the names in
-- the FROM lists are compared with the names of all views, both in upper case
-- and without special characters. V is used by U, L is the number of levels
-- between them, 0 for the view itself
LEVEL_1 AS (
  SELECT V, U, MIN(L) AS L
  FROM (
    SELECT U, SIGN(NR) AS L,
           MIN(CASE WHEN NR = 0 THEN U END) OVER (PARTITION BY TABLE_NAME) AS V
    FROM (
      -- NR 0 is the view itself, NR 1, 2, 3 are the tables in its FROM lists
      SELECT J.VIEW_SCHEMA || CHR(1) || J.VIEW_NAME AS U, N.NR,
             CASE WHEN N.NR > 0 THEN
               REGEXP_SUBSTR(J.TABLE_NAMES, '[^,]+', 1, N.NR) END AS T1,
             REPLACE(CASE WHEN N.NR = 0 THEN J.VIEW_SCHEMA ELSE J.SCOPE_SCHEMA
               END, '.', '') || '.' || CASE WHEN N.NR = 0 THEN
               REPLACE(J.VIEW_NAME, '.', '') END AS T2,
             CASE WHEN N.NR > 0 AND INSTR(LOCAL.T1, '.') > 0 THEN LOCAL.T1
               ELSE REGEXP_REPLACE(REGEXP_REPLACE(UPPER(LOCAL.T2), '[^ -~]',
               '_'), '[^A-Z0-9_.]', '') || LOCAL.T1 END AS TABLE_NAME
      FROM JUDGED J
      JOIN (SELECT LEVEL - 1 AS NR FROM SYS.DUAL CONNECT BY LEVEL <= 1001) N
        ON N.NR < LENGTH(J.TABLE_NAMES) -
          NVL(LENGTH(REPLACE(J.TABLE_NAMES, ',', '')), 0)))
  WHERE V IS NOT NULL
  GROUP BY V, U
),
-- Every step doubles the number of levels, up to 16. GROUP BY keeps every
-- pair of views only once, so the steps stay small
LEVEL_2 AS (
  SELECT A.V, B.U, MIN(A.L + B.L) AS L
  FROM LEVEL_1 A JOIN LEVEL_1 B ON A.U = B.V GROUP BY A.V, B.U
),
LEVEL_4 AS (
  SELECT A.V, B.U, MIN(A.L + B.L) AS L
  FROM LEVEL_2 A JOIN LEVEL_2 B ON A.U = B.V GROUP BY A.V, B.U
),
LEVEL_8 AS (
  SELECT A.V, B.U, MIN(A.L + B.L) AS L
  FROM LEVEL_4 A JOIN LEVEL_4 B ON A.U = B.V GROUP BY A.V, B.U
),
USED_VIEWS AS (
  SELECT V, COUNT(CASE WHEN L > 0 THEN 1 END) AS OTHER_VIEWS
  FROM (
    SELECT A.V, B.U, MIN(A.L + B.L) AS L
    FROM LEVEL_8 A JOIN LEVEL_8 B ON A.U = B.V GROUP BY A.V, B.U)
  GROUP BY V
)
-- Step 11: the result
SELECT CASE WHEN SEVERITY = '1 CRITICAL' AND OTHER_VIEWS >= 3
         THEN '0 START HERE' ELSE SEVERITY END AS SEVERITY,
       VIEW_SCHEMA, VIEW_NAME, NVL(OTHER_VIEWS, 0) AS USED_IN_VIEWS, FINDING,
       NR || ' of ' || PLACES AS PLACE, TRIM(SUBSTR(F4, 1, 120)) AS FOUND_TEXT,
       WHY_IT_IS_SLOW, SOLUTION,
       CASE WHEN NAME_STATE = 'OLD' THEN 'ATTENTION: OLD NAME (' ||
         CASE WHEN OLD_SCHEMA IS NOT NULL THEN OLD_SCHEMA || '.' END ||
         OLD_NAME || ')! Use ' || NEW_START END AS NAME_CHECK,
       CASE WHEN NAME_STATE IS NOT NULL AND OLD_SCHEMA IS NULL
           AND NO_SCHEMA IS NOT NULL
         THEN 'ATTENTION: VIEW NAME AND TABLES WITHOUT SCHEMA! Use ' ||
           NEW_START || ' and write ' || NEW_SCHEMA || ' in front of ' || NO_SCHEMA
         WHEN NAME_STATE IS NOT NULL AND OLD_SCHEMA IS NULL
         THEN 'ATTENTION: VIEW NAME WITHOUT SCHEMA! Use ' || NEW_START
         WHEN NO_SCHEMA IS NOT NULL
         THEN 'ATTENTION: TABLES WITHOUT SCHEMA! Write ' || NEW_SCHEMA ||
           ' in front of ' || NO_SCHEMA END AS SCHEMA_CHECK
FROM PLACES
LEFT JOIN USED_VIEWS ON V = VIEW_SCHEMA || CHR(1) || VIEW_NAME
ORDER BY 1, USED_IN_VIEWS DESC, VIEW_SCHEMA, VIEW_NAME, FINDING, NR;
