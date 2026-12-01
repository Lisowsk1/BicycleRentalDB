-- =============================================================================
-- Bicycle Rental: demonstration queries
-- =============================================================================
--
-- Prerequisites: all 31 migrations (V001-V031) applied and db/seeds/demo_seed.sql
--
-- How it works:
--   * The script looks up ids once as the superuser, then switches to the
--     application role (SET ROLE bicycle_app). Every operation below runs with
--     that role's privileges: it can call the functions and cannot touch tables.
--   * Rejections (section 8) are wrapped in pg_temp.expect_error(), which runs a
--     statement, requires it to fail with the stated SQLSTATE, and returns the
--     error message, so the script itself still ends without an error.
--   * The script can be run again. Fleet positions and rider status are restored
--     at the end (the only seeded state it changes is Katarzyna's uncertain
--     payment, which step 4.7 settles). History is append-only by design, so
--     every run adds rentals, payments, audit entries and maintenance records.
--
-- Expected output: the "Expected output" comments were captured from a freshly
-- migrated and seeded database on the first run. Ids and counts are therefore
-- the first-run values; later runs show higher ids and counts. Timestamps and
-- payment references are left out because they differ on every run.
-- =============================================================================

\set ON_ERROR_STOP on
\pset pager off
\pset null '(null)'
\x off

SELECT
    (SELECT account_id FROM bicycle_rental.account WHERE email = 'jan.kowalski@bicyclerental.local')       AS jan,
    (SELECT account_id FROM bicycle_rental.account WHERE email = 'marta.wisniewska@bicyclerental.local')   AS marta,
    (SELECT account_id FROM bicycle_rental.account WHERE email = 'tomasz.lewandowski@bicyclerental.local') AS tomasz,
    (SELECT account_id FROM bicycle_rental.account WHERE email = 'katarzyna.wojcik@bicyclerental.local')   AS kasia,
    (SELECT account_id FROM bicycle_rental.account WHERE email = 'anna.nowak@bicyclerental.local')         AS anna,
    (SELECT account_id FROM bicycle_rental.account WHERE email = 'piotr.zielinski@bicyclerental.local')    AS piotr,
    (SELECT station_id FROM bicycle_rental.station WHERE name = 'Central Station')      AS st_central,
    (SELECT station_id FROM bicycle_rental.station WHERE name = 'Market Square')        AS st_market,
    (SELECT station_id FROM bicycle_rental.station WHERE name = 'University Campus')    AS st_campus,
    (SELECT station_id FROM bicycle_rental.station WHERE name = 'Old Town Drop-Off')    AS st_old,
    (SELECT station_id FROM bicycle_rental.station WHERE name = 'Depot North (Closed)') AS st_closed,
    (SELECT provider_id FROM bicycle_rental.maintenance_provider WHERE is_active ORDER BY provider_id LIMIT 1)     AS prov_active,
    (SELECT provider_id FROM bicycle_rental.maintenance_provider WHERE NOT is_active ORDER BY provider_id LIMIT 1) AS prov_archived,
    (SELECT r.rental_id FROM bicycle_rental.rental r
       JOIN bicycle_rental.account a ON a.account_id = r.rider_id
      WHERE a.email = 'jan.kowalski@bicyclerental.local' AND r.end_time IS NULL)  AS jan_rental,
    (SELECT r.rental_id FROM bicycle_rental.rental r
       JOIN bicycle_rental.account a ON a.account_id = r.rider_id
      WHERE a.email = 'katarzyna.wojcik@bicyclerental.local' ORDER BY r.rental_id LIMIT 1) AS kasia_seed_rental,
    (SELECT r.rental_id FROM bicycle_rental.rental r
       JOIN bicycle_rental.account a ON a.account_id = r.rider_id
      WHERE a.email = 'tomasz.lewandowski@bicyclerental.local' ORDER BY r.rental_id LIMIT 1) AS tomasz_seed_rental
\gset

-- From here on every operation runs as the application role.
SET ROLE bicycle_app;

-- Helper: run a statement that must be rejected, and show the rule that rejected it.
CREATE FUNCTION pg_temp.expect_error(p_sqlstate text, p_sql text)
RETURNS TABLE (expected_sqlstate text, rejection_message text)
LANGUAGE plpgsql AS $$
DECLARE
    v_state text;
    v_msg   text;
BEGIN
    BEGIN
        EXECUTE p_sql;
    EXCEPTION WHEN OTHERS THEN
        v_state := SQLSTATE;
        v_msg   := SQLERRM;
    END;
    IF v_state IS NULL THEN
        RAISE EXCEPTION 'expected SQLSTATE % but the statement succeeded: %', p_sqlstate, p_sql;
    ELSIF v_state <> p_sqlstate THEN
        RAISE EXCEPTION 'expected SQLSTATE % but got % (%): %', p_sqlstate, v_state, v_msg, p_sql;
    END IF;
    RETURN QUERY SELECT v_state, v_msg;
END $$;


-- =============================================================================
-- 1. Authentication and rider profile lookup
-- =============================================================================

\echo '>> 1.1 Sign in (the email is matched case-insensitively)'
SELECT account_id, role, first_name, last_name, email, rider_status
  FROM bicycle_rental.authenticate_account('JAN.Kowalski@bicyclerental.local', 'SampleRider123!');
-- Expected output:
--  account_id | role  | first_name | last_name |              email               | rider_status
-- ------------+-------+------------+-----------+----------------------------------+--------------
--           1 | rider | Jan        | Kowalski  | jan.kowalski@bicyclerental.local | active
-- (1 row)

\echo '>> 1.2 A wrong password returns no row (no hint about which part was wrong)'
SELECT count(*) AS rows_returned
  FROM bicycle_rental.authenticate_account('jan.kowalski@bicyclerental.local', 'wrong-password');
-- Expected output:
--  rows_returned
-- ---------------
--              0
-- (1 row)

\echo '>> 1.3 A rider reads their own profile'
SELECT account_id, first_name, last_name, email, role, rider_status, block_reason
  FROM bicycle_rental.get_account(:jan, :jan);
-- Expected output:
--  account_id | first_name | last_name |              email               | role  | rider_status | block_reason
-- ------------+------------+-----------+----------------------------------+-------+--------------+--------------
--           1 | Jan        | Kowalski  | jan.kowalski@bicyclerental.local | rider | active       | (null)
-- (1 row)

\echo '>> 1.4 Staff read a rider profile'
SELECT account_id, first_name, last_name, role, rider_status
  FROM bicycle_rental.get_account(:anna, :marta);
-- Expected output:
--  account_id | first_name | last_name  | role  | rider_status
-- ------------+------------+------------+-------+--------------
--           4 | Marta      | Wisniewska | rider | active
-- (1 row)

\echo '>> 1.5 Staff list all riders'
SELECT account_id, first_name, last_name, rider_status, block_reason
  FROM bicycle_rental.list_riders(:anna)
 ORDER BY account_id;
-- Expected output:
--  account_id | first_name |  last_name  | rider_status |                      block_reason
-- ------------+------------+-------------+--------------+--------------------------------------------------------
--           1 | Jan        | Kowalski    | active       | (null)
--           4 | Marta      | Wisniewska  | active       | (null)
--           5 | Tomasz     | Lewandowski | blocked      | Unresolved brake damage reported after previous rental
--           6 | Katarzyna  | Wojcik      | active       | (null)
-- (4 rows)

\echo '>> 1.6 Staff list only blocked riders'
SELECT account_id, first_name, last_name, rider_status, block_reason
  FROM bicycle_rental.list_riders(:anna, 'blocked')
 ORDER BY account_id;
-- Expected output:
--  account_id | first_name |  last_name  | rider_status |                      block_reason
-- ------------+------------+-------------+--------------+--------------------------------------------------------
--           5 | Tomasz     | Lewandowski | blocked      | Unresolved brake damage reported after previous rental
-- (1 row)


-- =============================================================================
-- 2. Station availability and active tariffs
-- =============================================================================

\echo '>> 2.1 Availability at every station (only bicycles that can be rented now are counted)'
SELECT station_id, name, rental_enabled, return_enabled, regular_available, electric_available
  FROM bicycle_rental.get_station_availability(:jan, NULL)
 ORDER BY station_id;
-- Expected output:
--  station_id |         name         | rental_enabled | return_enabled | regular_available | electric_available
-- ------------+----------------------+----------------+----------------+-------------------+--------------------
--           1 | Central Station      | t              | t              |                 0 |                  0
--           2 | Market Square        | t              | t              |                 1 |                  0
--           3 | University Campus    | t              | t              |                 0 |                  2
--           4 | Old Town Drop-Off    | f              | t              |                 0 |                  0
--           5 | Depot North (Closed) | f              | f              |                 0 |                  0
-- (5 rows)

\echo '>> 2.2 Availability at one station'
SELECT station_id, name, regular_available, electric_available
  FROM bicycle_rental.get_station_availability(:jan, :st_campus);
-- Expected output:
--  station_id |       name        | regular_available | electric_available
-- ------------+-------------------+-------------------+--------------------
--           3 | University Campus |                 0 |                  2
-- (1 row)

\echo '>> 2.3 Active tariffs (one per bicycle type)'
SELECT bicycle_type, price_per_block, block_length_seconds, currency
  FROM bicycle_rental.get_active_tariffs(:jan)
 ORDER BY bicycle_type;
-- Expected output:
--  bicycle_type | price_per_block | block_length_seconds | currency
-- --------------+-----------------+----------------------+----------
--  regular      |            2.50 |                  900 | PLN
--  electric     |            4.50 |                  900 | PLN
-- (2 rows)

SELECT tariff_id AS tariff_regular  FROM bicycle_rental.get_active_tariffs(:jan) WHERE bicycle_type = 'regular'  \gset
SELECT tariff_id AS tariff_electric FROM bicycle_rental.get_active_tariffs(:jan) WHERE bicycle_type = 'electric' \gset

\echo '>> 2.4 Staff list the fleet (every bicycle, with its station, maintenance state and battery)'
SELECT bicycle_id, identifier, bicycle_type, maintenance_state, placement, station_name, battery_percentage
  FROM bicycle_rental.list_bicycles(:anna);
-- Expected output:
--  bicycle_id |  identifier  | bicycle_type |      maintenance_state      |      placement       |   station_name    | battery_percentage
-- ------------+--------------+--------------+-----------------------------+----------------------+-------------------+--------------------
--           1 | BIKE-REG-001 | regular      | serviceable                 | station              | Market Square     |             (null)
--           2 | BIKE-ELC-001 | electric     | serviceable                 | active_rental        | (null)            |                 85
--           3 | BIKE-REG-002 | regular      | serviceable                 | station              | Old Town Drop-Off |             (null)
--           4 | BIKE-REG-003 | regular      | serviceable                 | station              | Old Town Drop-Off |             (null)
--           5 | BIKE-REG-004 | regular      | unavailable_for_maintenance | station              | University Campus |             (null)
--           6 | BIKE-ELC-002 | electric     | serviceable                 | station              | University Campus |                 92
--           7 | BIKE-ELC-003 | electric     | serviceable                 | station              | University Campus |                 20
--           8 | BIKE-ELC-004 | electric     | serviceable                 | station              | University Campus |                 14
--           9 | BIKE-ELC-005 | electric     | serviceable                 | station              | University Campus |             (null)
--          10 | BIKE-ELC-006 | electric     | unavailable_for_maintenance | maintenance_provider | (null)            |                 48
-- (10 rows)

\echo '>> 2.5 Staff find a bicycle by the identifier on its frame (letter case is ignored)'
SELECT bicycle_id, identifier, bicycle_type, placement, station_name, battery_percentage
  FROM bicycle_rental.list_bicycles(:anna, 'bike-elc-004');
-- Expected output:
--  bicycle_id |  identifier  | bicycle_type | placement |   station_name    | battery_percentage
-- ------------+--------------+--------------+-----------+-------------------+--------------------
--           8 | BIKE-ELC-004 | electric     | station   | University Campus |                 14
-- (1 row)

-- The numeric ids used by the sections below come from the same function.
SELECT
    (SELECT bicycle_id FROM bicycle_rental.list_bicycles(:anna, 'BIKE-REG-001')) AS reg1,
    (SELECT bicycle_id FROM bicycle_rental.list_bicycles(:anna, 'BIKE-REG-002')) AS reg2,
    (SELECT bicycle_id FROM bicycle_rental.list_bicycles(:anna, 'BIKE-ELC-001')) AS elc1,
    (SELECT bicycle_id FROM bicycle_rental.list_bicycles(:anna, 'BIKE-ELC-003')) AS elc3,
    (SELECT bicycle_id FROM bicycle_rental.list_bicycles(:anna, 'BIKE-ELC-004')) AS elc4
\gset

\echo '>> 2.6 Filter by station and type: the electric bicycles at University Campus'
SELECT bicycle_id, identifier, station_name, battery_percentage
  FROM bicycle_rental.list_bicycles(:anna, p_station_id => :st_campus, p_bicycle_type => 'electric');
-- Expected output:
--  bicycle_id |  identifier  |   station_name    | battery_percentage
-- ------------+--------------+-------------------+--------------------
--           6 | BIKE-ELC-002 | University Campus |                 92
--           7 | BIKE-ELC-003 | University Campus |                 20
--           8 | BIKE-ELC-004 | University Campus |                 14
--           9 | BIKE-ELC-005 | University Campus |             (null)
-- (4 rows)


-- =============================================================================
-- 3. Rental lifecycle (rider: Marta Wisniewska)
-- =============================================================================

\echo '>> 3.1 Eligibility check: a free regular bicycle at an open station'
SELECT eligible, reason FROM bicycle_rental.check_rental_eligibility(:marta, :reg1);
-- Expected output:
--  eligible | reason
-- ----------+--------
--  t        | (null)
-- (1 row)

\echo '>> 3.2 Eligibility check: an electric bicycle with a battery below 20 percent'
SELECT eligible, reason FROM bicycle_rental.check_rental_eligibility(:marta, :elc4);
-- Expected output:
--  eligible |          reason
-- ----------+--------------------------
--  f        | battery_below_20_percent
-- (1 row)

\echo '>> 3.3 Start the rental (the tariff the rider was shown is passed along)'
SELECT rental_id AS marta_rental
  FROM bicycle_rental.start_rental(:marta, :reg1, :tariff_regular) \gset
SELECT rental_id, bicycle_identifier, pickup_station_name, state,
       price_per_block, block_length_seconds, currency
  FROM bicycle_rental.get_rental(:marta, :marta_rental);
-- Expected output:
--  rental_id | bicycle_identifier | pickup_station_name | state  | price_per_block | block_length_seconds | currency
-- -----------+--------------------+---------------------+--------+-----------------+----------------------+----------
--          5 | BIKE-REG-001       | Market Square       | active |            2.50 |                  900 | PLN
-- (1 row)

\echo '>> 3.4 The rider has exactly one active rental'
SELECT rental_id, bicycle_identifier, state FROM bicycle_rental.get_active_rental(:marta);
-- Expected output:
--  rental_id | bicycle_identifier | state
-- -----------+--------------------+--------
--          5 | BIKE-REG-001       | active
-- (1 row)

\echo '>> 3.5 Return the bicycle (the server sets the end time and the charge)'
SELECT (details).state, (details).return_station_name, (details).final_charge,
       (details).currency, completed_now
  FROM bicycle_rental.return_rental(:marta, :marta_rental, :st_market);
-- Expected output:
--    state   | return_station_name | final_charge | currency | completed_now
-- -----------+---------------------+--------------+----------+---------------
--  completed | Market Square       |         2.50 | PLN      | t
-- (1 row)

\echo '>> 3.6 Repeating the return is safe: the original completion is reported (completed_now = f)'
SELECT (details).state, (details).final_charge, completed_now
  FROM bicycle_rental.return_rental(:marta, :marta_rental, :st_market);
-- Expected output:
--    state   | final_charge | completed_now
-- -----------+--------------+---------------
--  completed |         2.50 | f
-- (1 row)

\echo '>> 3.7 Rental history, newest first'
SELECT rental_id, bicycle_identifier, pickup_station_name, return_station_name, state, final_charge
  FROM bicycle_rental.get_rental_history(:marta, 5, 0);
-- Expected output:
--  rental_id | bicycle_identifier | pickup_station_name | return_station_name |   state   | final_charge
-- -----------+--------------------+---------------------+---------------------+-----------+--------------
--          5 | BIKE-REG-001       | Market Square       | Market Square       | completed |         2.50
-- (1 row)

\echo '>> 3.8 Another rider (Jan) still has the rental seeded by V013 running'
SELECT rental_id, bicycle_identifier, pickup_station_name, state
  FROM bicycle_rental.get_active_rental(:jan);
-- Expected output:
--  rental_id | bicycle_identifier | pickup_station_name | state
-- -----------+--------------------+---------------------+--------
--          2 | BIKE-ELC-001       | Central Station     | active
-- (1 row)


-- =============================================================================
-- 4. Simulated payment flow
-- =============================================================================

\echo '>> 4.1 Request payment for the completed rental (the amount is the rental charge)'
SELECT payment_reference AS marta_pay_ref, status, amount, currency
  FROM bicycle_rental.request_payment(:marta, :marta_rental) \gset
SELECT :'marta_pay_ref' IS NOT NULL AS payment_reference_issued, :'status' AS status, :amount AS amount, :'currency' AS currency;
-- Expected output:
--  payment_reference_issued | status  | amount | currency
-- --------------------------+---------+--------+----------
--  t                        | pending |   2.50 | PLN
-- (1 row)

\echo '>> 4.2 Payment as shown to the rider before submission'
SELECT rental_id, charge, currency, payment_status, display_state, simulated
  FROM bicycle_rental.get_rental_payment(:marta, :marta_rental);
-- Expected output:
--  rental_id | charge | currency | payment_status | display_state | simulated
-- -----------+--------+----------+----------------+---------------+-----------
--          5 |   2.50 | PLN      | pending        | pending       | t
-- (1 row)

\echo '>> 4.3 Submit the payment to the simulator (a procedure, called with CALL)'
CALL bicycle_rental.submit_payment(:marta, :'marta_pay_ref');
-- Expected output:
--    status   | uncertain
-- ------------+-----------
--  successful | f
-- (1 row)

\echo '>> 4.4 Submitting again is idempotent: the same final status, no second charge'
CALL bicycle_rental.submit_payment(:marta, :'marta_pay_ref');
-- Expected output:
--    status   | uncertain
-- ------------+-----------
--  successful | f
-- (1 row)

\echo '>> 4.5 Payment after submission'
SELECT rental_id, charge, payment_status, display_state
  FROM bicycle_rental.get_rental_payment(:marta, :marta_rental);
-- Expected output:
--  rental_id | charge | payment_status | display_state
-- -----------+--------+----------------+---------------
--          5 |   2.50 | successful     | successful
-- (1 row)

\echo '>> 4.6 Seeded payments seen by staff: Katarzyna (pending, response lost) and Tomasz (failed)'
SELECT rental_id, charge, payment_status, display_state
  FROM bicycle_rental.get_rental_payment(:anna, :kasia_seed_rental);
SELECT rental_id, charge, payment_status, display_state
  FROM bicycle_rental.get_rental_payment(:anna, :tomasz_seed_rental);
-- Expected output:
--  rental_id | charge | payment_status | display_state
-- -----------+--------+----------------+---------------
--          3 |   2.50 | pending        | pending
-- (1 row)
--
--  rental_id | charge | payment_status | display_state
-- -----------+--------+----------------+---------------
--          4 |   7.50 | failed         | failed
-- (1 row)

\echo '>> 4.7 Recovering the uncertain payment: submitting again settles it'
SELECT payment_reference AS kasia_pay_ref
  FROM bicycle_rental.get_rental_payment(:anna, :kasia_seed_rental) \gset
CALL bicycle_rental.submit_payment(:kasia, :'kasia_pay_ref');
SELECT rental_id, payment_status, display_state
  FROM bicycle_rental.get_rental_payment(:anna, :kasia_seed_rental);
-- Expected output:
--    status   | uncertain
-- ------------+-----------
--  successful | f
-- (1 row)
--
--  rental_id | payment_status | display_state
-- -----------+----------------+---------------
--          3 | successful     | successful
-- (1 row)

\echo '>> 4.8 All payments of one rider'
SELECT rental_id, payment_status, amount, currency
  FROM bicycle_rental.list_rider_payments(:anna, :kasia)
 ORDER BY rental_id;
-- Expected output:
--  rental_id | payment_status | amount | currency
-- -----------+----------------+--------+----------
--          3 | successful     |   2.50 | PLN
-- (1 row)


-- =============================================================================
-- 5. Staff operations
-- =============================================================================

\echo '>> 5.1 Block a rider (audited); a blocked rider cannot start a rental'
SELECT bicycle_rental.block_rider(:anna, :kasia, 'Unpaid damages') AS blocked;
SELECT account_id, first_name, rider_status, block_reason
  FROM bicycle_rental.list_riders(:anna, 'blocked')
 ORDER BY account_id;
SELECT eligible, reason FROM bicycle_rental.check_rental_eligibility(:kasia, :elc3);
-- Expected output:
--  blocked
-- ---------
--  t
-- (1 row)
--
--  account_id | first_name | rider_status |                      block_reason
-- ------------+------------+--------------+--------------------------------------------------------
--           5 | Tomasz     | blocked      | Unresolved brake damage reported after previous rental
--           6 | Katarzyna  | blocked      | Unpaid damages
-- (2 rows)
--
--  eligible |    reason
-- ----------+---------------
--  f        | rider_blocked
-- (1 row)

\echo '>> 5.2 Unblock the rider again (audited)'
SELECT bicycle_rental.unblock_rider(:anna, :kasia) AS unblocked;
SELECT eligible, reason FROM bicycle_rental.check_rental_eligibility(:kasia, :elc3);
-- Expected output:
--  unblocked
-- -----------
--  t
-- (1 row)
--
--  eligible | reason
-- ----------+--------
--  t        | (null)
-- (1 row)

\echo '>> 5.3 Staff-assisted return: Katarzyna rents an electric bicycle ...'
SELECT rental_id AS kasia_rental
  FROM bicycle_rental.start_rental(:kasia, :elc3) \gset
\echo '   ... staff find the active rental by bicycle identifier ...'
SELECT rental_id, rider_email, bicycle_identifier, pickup_station_name, price_per_block
  FROM bicycle_rental.search_active_rentals(:anna, p_bicycle_identifier => 'BIKE-ELC-003');
\echo '   ... and complete it on her behalf (audited)'
SELECT (details).state, (details).returned_by_staff, (details).final_charge, completed_now
  FROM bicycle_rental.staff_return_rental(:anna, :kasia_rental, :st_campus);
-- Expected output:
--    ... staff find the active rental by bicycle identifier ...
--  rental_id |             rider_email              | bicycle_identifier | pickup_station_name | price_per_block
-- -----------+--------------------------------------+--------------------+---------------------+-----------------
--          6 | katarzyna.wojcik@bicyclerental.local | BIKE-ELC-003       | University Campus   |            4.50
-- (1 row)
--
--    ... and complete it on her behalf (audited)
--    state   | returned_by_staff | final_charge | completed_now
-- -----------+-------------------+--------------+---------------
--  completed | t                 |         4.50 | t
-- (1 row)

\echo '>> 5.4 Station transfer: BIKE-REG-001 moves from Market Square to Central Station'
SELECT transfer_id, bicycle_id, from_station_id, to_station_id, reason
  FROM bicycle_rental.transfer_bicycle(:anna, :reg1, :st_market, :st_central, 'Rebalancing for the evening peak');
-- Expected output:
--  transfer_id | bicycle_id | from_station_id | to_station_id |              reason
-- -------------+------------+-----------------+---------------+----------------------------------
--            2 |          1 |               2 |             1 | Rebalancing for the evening peak
-- (1 row)

\echo '>> 5.5 ... and back again, so the demonstration leaves the fleet where it was'
SELECT transfer_id, from_station_id, to_station_id, reason
  FROM bicycle_rental.transfer_bicycle(:anna, :reg1, :st_central, :st_market, 'Rebalancing finished');
-- Expected output:
--  transfer_id | from_station_id | to_station_id |        reason
-- -------------+-----------------+---------------+----------------------
--            3 |               1 |             2 | Rebalancing finished
-- (1 row)

\echo '>> 5.6 Movement history of the bicycle, newest first'
SELECT movement_type, from_station_id, to_station_id, reason
  FROM bicycle_rental.get_bicycle_movement_history(:anna, :reg1, 5, 0);
-- Expected output:
--   movement_type   | from_station_id | to_station_id |              reason
-- ------------------+-----------------+---------------+----------------------------------
--  station_transfer |               1 |             2 | Rebalancing finished
--  station_transfer |               2 |             1 | Rebalancing for the evening peak
-- (2 rows)


-- =============================================================================
-- 6. Fault and maintenance workflow
-- =============================================================================

\echo '>> 6.1 A rider reports a fault'
SELECT bicycle_rental.submit_fault_report(:marta, :reg2, 'tyres', 'minor', 'Rear tyre is worn smooth') AS fault_report \gset
SELECT report_id, bicycle_identifier, category, severity, status
  FROM bicycle_rental.get_fault_report(:anna, :fault_report);
-- Expected output:
--  report_id | bicycle_identifier | category | severity | status
-- -----------+--------------------+----------+----------+--------
--          2 | BIKE-REG-002       | tyres    | minor    | open
-- (1 row)

\echo '>> 6.2 Staff hand the bicycle over to an active maintenance provider (audited)'
SELECT bicycle_rental.handover_to_maintenance(:anna, :reg2, :prov_active) AS handed_over;
SELECT movement_type, from_station_id, provider_id, maintenance_state_before, maintenance_state_after
  FROM bicycle_rental.get_bicycle_movement_history(:anna, :reg2, 1, 0);
-- Expected output:
--  handed_over
-- -------------
--
-- (1 row)
--
--     movement_type     | from_station_id | provider_id | maintenance_state_before |   maintenance_state_after
-- ----------------------+-----------------+-------------+--------------------------+-----------------------------
--  maintenance_handover |               4 |           1 | serviceable              | unavailable_for_maintenance
-- (1 row)

\echo '>> 6.3 Open a maintenance job, link the fault report, start the job'
SELECT bicycle_rental.open_maintenance_job(:anna, :reg2, :prov_active, :piotr) AS job \gset
SELECT bicycle_rental.link_fault_report_to_job(:anna, :fault_report, :job) AS linked;
SELECT bicycle_rental.start_maintenance_job(:anna, :job) AS started;
SELECT job_id, bicycle_identifier, status FROM bicycle_rental.get_maintenance_job(:anna, :job);
-- Expected output:
--  linked
-- --------
--  t
-- (1 row)
--
--  started
-- ---------
--  t
-- (1 row)
--
--  job_id | bicycle_identifier |   status
-- --------+--------------------+-------------
--       2 | BIKE-REG-002       | in_progress
-- (1 row)

\echo '>> 6.4 Add two tasks and complete them'
SELECT bicycle_rental.add_maintenance_task(:anna, :job, 'inspection', 'Inspect both tyres') AS task_inspection \gset
SELECT bicycle_rental.add_maintenance_task(:anna, :job, 'repair', 'Replace the rear tyre')  AS task_repair \gset
SELECT bicycle_rental.complete_maintenance_task(:piotr, :job, :task_inspection, 'Rear tyre worn beyond the limit') AS inspection_done;
SELECT bicycle_rental.complete_maintenance_task(:piotr, :job, :task_repair, 'Rear tyre replaced') AS repair_done;
SELECT task_no, task_type, description, outcome
  FROM bicycle_rental.list_maintenance_tasks(:anna, :job)
 ORDER BY task_no;
-- Expected output:
--  inspection_done
-- -----------------
--
-- (1 row)
--
--  repair_done
-- -------------
--
-- (1 row)
--
--  task_no | task_type  |      description      |             outcome
-- ---------+------------+-----------------------+---------------------------------
--        1 | inspection | Inspect both tyres    | Rear tyre worn beyond the limit
--        2 | repair     | Replace the rear tyre | Rear tyre replaced
-- (2 rows)

\echo '>> 6.5 Complete the job and resolve the fault report'
SELECT bicycle_rental.complete_maintenance_job(:anna, :job, 'Tyre replaced, bicycle tested') AS job_completed;
SELECT bicycle_rental.review_fault_report(:anna, :fault_report, 'resolved', :job) AS reviewed;
SELECT job_id, status, resolution FROM bicycle_rental.get_maintenance_job(:anna, :job);
SELECT report_id, status, maintenance_job_id FROM bicycle_rental.list_fault_reports(:anna, :reg2);
-- Expected output:
--  job_completed
-- ---------------
--
-- (1 row)
--
--  reviewed
-- ----------
--  t
-- (1 row)
--
--  job_id |  status   |          resolution
-- --------+-----------+-------------------------------
--       2 | completed | Tyre replaced, bicycle tested
-- (1 row)
--
--  report_id |  status  | maintenance_job_id
-- -----------+----------+--------------------
--          2 | resolved |                  2
-- (1 row)

\echo '>> 6.6 The bicycle comes back from maintenance to Old Town Drop-Off, serviceable (audited)'
SELECT bicycle_rental.return_from_maintenance(:anna, :reg2, :st_old, 'serviceable') AS returned;
SELECT movement_type, to_station_id, provider_id, maintenance_state_before, maintenance_state_after
  FROM bicycle_rental.get_bicycle_movement_history(:anna, :reg2, 2, 0);
-- Expected output:
--  returned
-- ----------
--
-- (1 row)
--
--     movement_type     | to_station_id | provider_id |  maintenance_state_before   |   maintenance_state_after
-- ----------------------+---------------+-------------+-----------------------------+-----------------------------
--  maintenance_return   |             4 |           1 | unavailable_for_maintenance | serviceable
--  maintenance_handover |        (null) |           1 | serviceable                 | unavailable_for_maintenance
-- (2 rows)


-- =============================================================================
-- 7. Usage statistics and the administrative audit log
-- =============================================================================

\echo '>> 7.1 Usage statistics over all completed rentals'
SELECT completed_count, total_duration_seconds > 0 AS has_duration, average_duration_seconds >= 0 AS has_average
  FROM bicycle_rental.get_usage_statistics(:anna);
-- Expected output:
--  completed_count | has_duration | has_average
-- -----------------+--------------+-------------
--                5 | t            | t
-- (1 row)

\echo '>> 7.2 Completed rentals per pickup/return station pair'
SELECT pickup_station_name, return_station_name, completed_count
  FROM bicycle_rental.get_station_pair_statistics(:anna)
 ORDER BY pickup_station_name, return_station_name;
-- Expected output:
--  pickup_station_name | return_station_name | completed_count
-- ---------------------+---------------------+-----------------
--  Central Station     | Market Square       |               1
--  Market Square       | Market Square       |               1
--  Market Square       | Old Town Drop-Off   |               1
--  University Campus   | Old Town Drop-Off   |               1
--  University Campus   | University Campus   |               1
-- (5 rows)

\echo '>> 7.3 Audit log: how many entries per action type'
SELECT action_type, count(*) AS entries
  FROM bicycle_rental.list_audit_entries(:anna)
 GROUP BY action_type
 ORDER BY action_type;
-- Expected output:
--         action_type        | entries
-- ---------------------------+---------
--  rider_block               |       2
--  rider_unblock             |       1
--  station_create            |       3
--  maintenance_handover      |       2
--  maintenance_return        |       1
--  staff_return              |       2
--  fault_report_link         |       2
--  fault_report_review       |       1
--  maintenance_job_open      |       2
--  maintenance_job_start     |       2
--  maintenance_job_complete  |       1
--  maintenance_task_add      |       4
--  maintenance_task_complete |       3
-- (13 rows)

\echo '>> 7.4 Audit entries with their detail rows: everything that happened to one rider (Katarzyna)'
SELECT action_type, detail_no, subject_record_type, field_name, previous_value, new_value
  FROM bicycle_rental.list_audit_entries_with_details(:anna, p_record_type => 'Rider', p_record_id => :kasia)
 ORDER BY audit_id, detail_no;
-- Expected output:
--   action_type  | detail_no | subject_record_type |  field_name  |  previous_value  |    new_value
-- ---------------+-----------+---------------------+--------------+------------------+------------------
--  rider_block   |         1 | Rider               | status       | "active"         | "blocked"
--  rider_block   |         2 | Rider               | block_reason | (null)           | "Unpaid damages"
--  rider_unblock |         1 | Rider               | status       | "blocked"        | "active"
--  rider_unblock |         2 | Rider               | block_reason | "Unpaid damages" | (null)
-- (4 rows)

\echo '>> 7.5 Audit entry for the staff-assisted return of section 5.3, with its detail rows'
SELECT action_type, subject_record_type, field_name, previous_value, new_value
  FROM bicycle_rental.list_audit_entries_with_details(:anna, p_action_type => 'staff_return', p_record_id => :kasia_rental)
 WHERE field_name <> 'end_time'   -- the timestamp differs on every run
 ORDER BY detail_no;
-- Expected output:
--  action_type  | subject_record_type |      field_name      | previous_value  | new_value
-- --------------+---------------------+----------------------+-----------------+-----------
--  staff_return | Rental              | rider_id             | 6               | 6
--  staff_return | Rental              | bicycle_id           | 7               | 7
--  staff_return | Rental              | return_station_id    | (null)          | 3
--  staff_return | Rental              | final_charge         | (null)          | 4.50
--  staff_return | Rental              | returned_by_staff_id | (null)          | 2
--  staff_return | Bicycle             | placement            | "active_rental" | "station"
--  staff_return | Bicycle             | current_station_id   | (null)          | 3
-- (7 rows)


-- =============================================================================
-- 8. Business-rule rejections (each statement must fail; the message is shown)
-- =============================================================================

\echo '>> 8.1 A blocked rider cannot start a rental'
SELECT * FROM pg_temp.expect_error('55000',
    format('SELECT * FROM bicycle_rental.start_rental(%s, %s)', :tomasz, :reg1));
-- Expected output:
--  expected_sqlstate |         rejection_message
-- -------------------+------------------------------------
--  55000             | rental cannot start: rider_blocked
-- (1 row)

\echo '>> 8.2 A rider with an active rental cannot start a second one'
SELECT * FROM pg_temp.expect_error('55000',
    format('SELECT * FROM bicycle_rental.start_rental(%s, %s)', :jan, :reg1));
-- Expected output:
--  expected_sqlstate |              rejection_message
-- -------------------+----------------------------------------------
--  55000             | rental cannot start: rider_has_active_rental
-- (1 row)

\echo '>> 8.3 A bicycle that is already rented cannot be rented again'
SELECT * FROM pg_temp.expect_error('55000',
    format('SELECT * FROM bicycle_rental.start_rental(%s, %s)', :marta, :elc1));
-- Expected output:
--  expected_sqlstate |               rejection_message
-- -------------------+------------------------------------------------
--  55000             | rental cannot start: bicycle_has_active_rental
-- (1 row)

\echo '>> 8.4 A bicycle at a station with rentals disabled cannot be rented'
SELECT * FROM pg_temp.expect_error('55000',
    format('SELECT * FROM bicycle_rental.start_rental(%s, %s)', :marta, :reg2));
-- Expected output:
--  expected_sqlstate |              rejection_message
-- -------------------+----------------------------------------------
--  55000             | rental cannot start: station_rental_disabled
-- (1 row)

\echo '>> 8.5 An electric bicycle below 20 percent battery cannot be rented'
SELECT * FROM pg_temp.expect_error('55000',
    format('SELECT * FROM bicycle_rental.start_rental(%s, %s)', :marta, :elc4));
-- Expected output:
--  expected_sqlstate |               rejection_message
-- -------------------+-----------------------------------------------
--  55000             | rental cannot start: battery_below_20_percent
-- (1 row)

\echo '>> 8.6 Stale pricing terms (the electric tariff offered for a regular bicycle) are refused'
SELECT * FROM pg_temp.expect_error('22023',
    format('SELECT * FROM bicycle_rental.start_rental(%s, %s, %s)', :marta, :reg1, :tariff_electric));
-- Expected output:
--  expected_sqlstate |                  rejection_message
-- -------------------+------------------------------------------------------
--  22023             | displayed pricing terms are stale; refresh and retry
-- (1 row)

\echo '>> 8.7 A bicycle cannot be returned to a station that does not accept returns'
SELECT * FROM pg_temp.expect_error('55000',
    format('SELECT * FROM bicycle_rental.return_rental(%s, %s, %s)', :jan, :jan_rental, :st_closed));
-- Expected output:
--  expected_sqlstate |            rejection_message
-- -------------------+------------------------------------------
--  55000             | return station 5 does not accept returns
-- (1 row)

\echo '>> 8.8 A rider cannot see or return another rider''s rental (reported as not found)'
SELECT * FROM pg_temp.expect_error('P0002',
    format('SELECT * FROM bicycle_rental.return_rental(%s, %s, %s)', :marta, :jan_rental, :st_central));
-- Expected output:
--  expected_sqlstate | rejection_message
-- -------------------+--------------------
--  P0002             | rental 2 not found
-- (1 row)

\echo '>> 8.9 Staff-only operations refuse a rider (listing riders, looking up bicycles)'
SELECT * FROM pg_temp.expect_error('42501',
    format('SELECT * FROM bicycle_rental.list_riders(%s)', :marta));
SELECT * FROM pg_temp.expect_error('42501',
    format('SELECT * FROM bicycle_rental.list_bicycles(%s)', :marta));
-- Expected output:
--  expected_sqlstate |    rejection_message
-- -------------------+-------------------------
--  42501             | operation not permitted
-- (1 row)
--
--  expected_sqlstate |    rejection_message
-- -------------------+-------------------------
--  42501             | operation not permitted
-- (1 row)

\echo '>> 8.10 A transfer must start where the bicycle actually is'
SELECT * FROM pg_temp.expect_error('55000',
    format('SELECT * FROM bicycle_rental.transfer_bicycle(%s, %s, %s, %s)', :anna, :reg1, :st_central, :st_closed));
-- Expected output:
--  expected_sqlstate |       rejection_message
-- -------------------+-------------------------------
--  55000             | bicycle 1 is not at station 1
-- (1 row)

\echo '>> 8.11 A bicycle cannot be handed over to an archived maintenance provider'
SELECT * FROM pg_temp.expect_error('22023',
    format('SELECT bicycle_rental.handover_to_maintenance(%s, %s, %s)', :anna, :reg1, :prov_archived));
-- Expected output:
--  expected_sqlstate |               rejection_message
-- -------------------+-----------------------------------------------
--  22023             | maintenance provider must exist and be active
-- (1 row)

\echo '>> 8.12 Registering an email that exists (in any letter case) is refused'
SELECT * FROM pg_temp.expect_error('23505',
    $$SELECT bicycle_rental.register_rider('Jan', 'Duplicate', 'JAN.KOWALSKI@bicyclerental.local', 'Password123!')$$);
-- Expected output:
--  expected_sqlstate |          rejection_message
-- -------------------+-------------------------------------
--  23505             | email address is already registered
-- (1 row)

\echo '>> 8.13 The application role has no direct table access and cannot provision staff'
SELECT * FROM pg_temp.expect_error('42501', 'SELECT * FROM bicycle_rental.rental');
SELECT * FROM pg_temp.expect_error('42501', 'DELETE FROM bicycle_rental.audit_entry');
SELECT * FROM pg_temp.expect_error('42501', 'DELETE FROM bicycle_rental.rental');
SELECT * FROM pg_temp.expect_error('42501',
    $$SELECT bicycle_rental.provision_staff('Eve', 'Intruder', 'eve@bicyclerental.local', 'Password123!')$$);
-- Expected output:
--  expected_sqlstate |         rejection_message
-- -------------------+------------------------------------
--  42501             | permission denied for table rental
-- (1 row)
--
--  expected_sqlstate |            rejection_message
-- -------------------+-----------------------------------------
--  42501             | permission denied for table audit_entry
-- (1 row)
--
--  expected_sqlstate |         rejection_message
-- -------------------+------------------------------------
--  42501             | permission denied for table rental
-- (1 row)
--
--  expected_sqlstate |               rejection_message
-- -------------------+------------------------------------------------
--  42501             | permission denied for function provision_staff
-- (1 row)

-- Even a superuser cannot rewrite history: the triggers reject the change.
SELECT audit_id AS some_audit FROM bicycle_rental.list_audit_entries(:anna) ORDER BY audit_id LIMIT 1 \gset
RESET ROLE;

\echo '>> 8.14 Even as superuser, audit entries and rentals cannot be deleted or rewritten'
SELECT * FROM pg_temp.expect_error('P0001',
    format('DELETE FROM bicycle_rental.audit_entry WHERE audit_id = %s', :some_audit));
SELECT * FROM pg_temp.expect_error('P0001',
    format('UPDATE bicycle_rental.audit_entry SET staff_id = staff_id WHERE audit_id = %s', :some_audit));
SELECT * FROM pg_temp.expect_error('23000',
    format('DELETE FROM bicycle_rental.rental WHERE rental_id = %s', :marta_rental));
-- Expected output:
--  expected_sqlstate |                         rejection_message
-- -------------------+--------------------------------------------------------------------
--  P0001             | Audit tables are append-only: DELETE on audit_entry is prohibited.
-- (1 row)
--
--  expected_sqlstate |                         rejection_message
-- -------------------+--------------------------------------------------------------------
--  P0001             | Audit tables are append-only: UPDATE on audit_entry is prohibited.
-- (1 row)
--
--  expected_sqlstate |               rejection_message
-- -------------------+------------------------------------------------
--  23000             | Rental records cannot be deleted operationally
-- (1 row)

\echo '>> Done. All demonstration queries ran.'
