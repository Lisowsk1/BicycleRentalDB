# Bicycle Rental System - Data Dictionary (`bicycle_rental` Schema)

This document specifies every custom `ENUM` type, composite type, view, table, column, constraint, index, and trigger invariant in the `bicycle_rental` PostgreSQL schema as defined by migrations `V001` through `V031`.

---

## 1. Schema Conventions & Access Boundaries

* **Schema:** `bicycle_rental` (`V001`).
* **Helper Functions:**
  * `bicycle_rental.trim_ws(text)` (`IMMUTABLE STRICT PARALLEL SAFE`, `V004`) strips all leading and trailing whitespace (`^\s+|\s+$`) and is used in `CHECK` constraints and unique indexes.
  * `bicycle_rental.normalize_email(text)` (`IMMUTABLE STRICT PARALLEL SAFE`, `V004`) returns `lower(trim_ws(email))`.
  * `bicycle_rental.is_privileged_setup()` and `bicycle_rental.is_privileged_reset()` (`V016`, hardened in `V023`) require **both** the transaction-local setting (`bicycle_rental.privileged_setup` / `bicycle_rental.privileged_reset` set to `'on'` or `'true'`) **and** `session_user` membership in the `bicycle_setup` role.
* **Referential Integrity:** All operational foreign keys use `ON UPDATE RESTRICT ON DELETE RESTRICT` (or `NO ACTION` where noted) so historical and master records cannot be orphaned or re-keyed.
* **Access Control (`V022`, `V023`, `V029`, `V030`):** Direct table privileges are not granted to `PUBLIC` or the application role `bicycle_app`. Application traffic interacts exclusively through `SECURITY DEFINER` routines (and the top-level `submit_payment` procedure), while setup/maintenance administration uses `bicycle_setup`.

---

## 2. Custom ENUM Types

### 2.1 Domain & Audit ENUM Types

| ENUM Type | Migration | Allowed Values | Description |
| :--- | :--- | :--- | :--- |
| `account_role` | `V004` | `'rider'`, `'staff'` | Role discriminator for `account` and its disjoint `rider` / `staff` subtypes. |
| `rider_status` | `V004` | `'active'`, `'blocked'` | Operational standing of a rider account; `'blocked'` riders cannot start new rentals. |
| `bicycle_type` | `V002` | `'regular'`, `'electric'` | Classification of bicycles and tariffs; determines whether an `electric_bicycle` subtype row is required. |
| `maintenance_state` | `V008` | `'serviceable'`, `'unavailable_for_maintenance'` | Operational readiness of a bicycle independent of its physical placement. |
| `bicycle_placement` *(logical: `placement_type`)* | `V008` | `'station'`, `'active_rental'`, `'maintenance_provider'` | Physical custody/location state of a bicycle; governs nullability of `current_station_id` and `current_provider_id`. |
| `payment_status` | `V011` | `'pending'`, `'successful'`, `'failed'` | Lifecycle state of a rental payment and retained simulator outcomes. |
| `fault_category` | `V018` | `'brakes'`, `'tyres'`, `'drivetrain'`, `'battery'`, `'electrical'`, `'other'` | Functional subsystem affected by a reported bicycle fault. |
| `fault_severity` | `V018` | `'minor'`, `'major'`, `'critical'` | Severity classification assigned when submitting a fault report. |
| `fault_status` | `V018` | `'open'`, `'resolved'`, `'rejected'` | Review lifecycle state of a fault report (`'resolved'` and `'rejected'` are terminal). |
| `maintenance_job_status` | `V018` | `'open'`, `'in_progress'`, `'completed'`, `'cancelled'` | Lifecycle state of a maintenance job (`'completed'` and `'cancelled'` are terminal). |
| `maintenance_task_type` | `V018` | `'inspection'`, `'repair'`, `'battery_check'`, `'test'` | Classification of an individual work item inside a maintenance job. |
| `audit_action_type` | `V002`, `V027` | `'rider_block'`, `'rider_unblock'`, `'station_create'`, `'station_update'`, `'maintenance_handover'`, `'maintenance_return'`, `'maintenance_state_update'`, `'staff_return'`, `'fault_report_submit'`, `'fault_report_link'`, `'fault_report_review'`, `'maintenance_job_open'`, `'maintenance_job_assign'`, `'maintenance_job_start'`, `'maintenance_job_complete'`, `'maintenance_job_cancel'`, `'maintenance_task_add'`, `'maintenance_task_complete'` | Audited staff action classification on `audit_entry` (8 initial values in `V002` + 10 fault/maintenance values in `V027`). |
| `audit_record_type` | `V002`, `V027` | `'Rider'`, `'Bicycle'`, `'Station'`, `'Rental'`, `'FaultReport'`, `'MaintenanceJob'` | Polymorphic logical entity discriminator used by `audit_entry.primary_record_type` and `audit_detail.subject_record_type` (4 initial values in `V002` + 2 values in `V027`). |

### 2.2 Internal Payment-Simulator ENUM Types (`V016`)

| ENUM Type | Migration | Allowed Values | Description |
| :--- | :--- | :--- | :--- |
| `simulator_scenario` | `V016` | `'success'`, `'failure'`, `'success_lost_response'`, `'unavailable'` | Deterministic test/simulation outcome configured per rental in `payment_simulator_scenario`. |
| `payment_event_type` | `V016` | `'requested'`, `'submission_attempted'`, `'submission_unconfirmed'`, `'confirmed_successful'`, `'confirmed_failed'` | Lifecycle event classification recorded in `payment_event`. |

---

## 3. Composite Types & Views

### 3.1 `rental_details` (`TYPE`, `V014`)

Return shape used by `start_rental`, `return_rental`, `staff_return_rental`, `get_active_rental`, `get_rental_history`, and `get_rental`.

| Attribute | Data Type | Description |
| :--- | :--- | :--- |
| `rental_id` | `bigint` | Unique identifier of the rental. |
| `rider_id` | `bigint` | Account ID of the renting rider. |
| `bicycle_id` | `bigint` | Unique identifier of the rented bicycle. |
| `bicycle_identifier` | `text` | Human-readable frame identifier of the bicycle. |
| `bicycle_type` | `bicycle_rental.bicycle_type` | Type of the bicycle (`'regular'` or `'electric'`). |
| `pickup_station_id` | `bigint` | Station ID where the rental started. |
| `pickup_station_name` | `text` | Name of the pickup station. |
| `return_station_id` | `bigint` | Station ID where the bicycle was returned (`NULL` while active). |
| `return_station_name` | `text` | Name of the return station (`NULL` while active). |
| `start_time` | `timestamptz` | Server timestamp when the rental started. |
| `end_time` | `timestamptz` | Server timestamp when the rental completed (`NULL` while active). |
| `state` | `text` | Derived lifecycle label: `'active'` (`end_time IS NULL`) or `'completed'`. |
| `price_per_block` | `numeric` | Captured tariff block price at rental start. |
| `block_length_seconds` | `integer` | Captured tariff billing block duration in seconds. |
| `currency` | `text` | Captured ISO currency code. |
| `final_charge` | `numeric` | Calculated total charge at completion (`NULL` while active). |
| `returned_by_staff` | `boolean` | `true` when completed via staff-assisted return (`returned_by_staff_id IS NOT NULL`). |

### 3.2 `bicycle_movement` (`TYPE`, `V021`)

Return shape of `get_bicycle_movement_history`, unifying station transfers (`bicycle_transfer`) with maintenance handovers and returns (`audit_entry` / `audit_detail`).

| Attribute | Data Type | Description |
| :--- | :--- | :--- |
| `movement_type` | `text` | `'station_transfer'`, `'maintenance_handover'`, or `'maintenance_return'`. |
| `occurred_at` | `timestamptz` | Timestamp when the movement occurred. |
| `performed_by_staff_id` | `bigint` | Staff account ID that executed the movement. |
| `from_station_id` | `bigint` | Origin station ID (`NULL` on `maintenance_return`). |
| `to_station_id` | `bigint` | Destination station ID (`NULL` on `maintenance_handover`). |
| `provider_id` | `bigint` | Maintenance provider ID (`NULL` on `station_transfer`). |
| `maintenance_state_before` | `text` | Prior `maintenance_state` (`NULL` on `station_transfer`). |
| `maintenance_state_after` | `text` | Resulting `maintenance_state` (`NULL` on `station_transfer`). |
| `reason` | `text` | Optional transfer reason (`NULL` on maintenance movements). |
| `record_id` | `bigint` | Source `transfer_id` (for transfers) or `audit_id` (for maintenance movements). |

### 3.3 `v_rentable_bicycle` (`VIEW`, `V010`)

Canonical definition of rental eligibility: bicycles where `placement = 'station'`, `maintenance_state = 'serviceable'`, the current station has `rental_enabled = true`, and (for `'electric'` bicycles) `battery_percentage >= 20`. Exposes `(bicycle_id, bicycle_type, station_id)`.

---

## 4. Tables

### 4.1 `account` (`V004`, `V005`)

Supertype storing authentication credentials, display identity, and immutable role classification for all system users.

| Column | Data Type | Nullable | Default | Keys / Constraints | Description |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `account_id` | `bigint` | NO | `GENERATED ALWAYS AS IDENTITY` | `PK (pk_account)`, `UQ (uq_account_id_role)` with `role` | Surrogate primary key identifying the account. |
| `first_name` | `text` | NO | - | `CHECK (ck_account_first_name_not_blank)` | Given name; must contain non-whitespace characters. |
| `last_name` | `text` | NO | - | `CHECK (ck_account_last_name_not_blank)` | Family name; must contain non-whitespace characters. |
| `email` | `text` | NO | - | `CHECK (ck_account_email_trimmed_not_empty)`, `UX (ux_account_email_normalized)` | Display email address (trimmed, case preserved; unique on `lower(trim_ws(email))`). |
| `password_hash` | `text` | NO | - | `CHECK (ck_account_password_hash_bcrypt)` | Bcrypt password hash matching `^\$2[aby]\$[0-9]{2}\$.{53}$`. |
| `role` | `bicycle_rental.account_role` | NO | - | `UQ (uq_account_id_role)` with `account_id` | Immutable specialization discriminator (`'rider'` or `'staff'`). |

* **Indexes:** `ux_account_email_normalized` (`UNIQUE` on `bicycle_rental.normalize_email(email)`).
* **Triggers (`V005`):** `trg_account_identity_role_immutable` (forbids updates to `account_id` and `role`), `ctrg_account_has_matching_subtype` (`DEFERRABLE INITIALLY DEFERRED`, enforces exact 1:1 specialization into `rider` or `staff` at commit), `trg_account_no_delete` (prohibits `DELETE`).

---

### 4.2 `rider` (`V004`, `V005`)

Subtype of `account` for end users who rent bicycles.

| Column | Data Type | Nullable | Default | Keys / Constraints | Description |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `account_id` | `bigint` | NO | - | `PK (pk_rider)`, `FK (fk_rider_account)` -> `account(account_id, role)` | Account identifier shared with `account`. |
| `status` | `bicycle_rental.rider_status` | NO | `'active'` | `CHECK (ck_rider_block_reason_only_when_blocked)` | Standing of the rider (`'active'` or `'blocked'`). |
| `block_reason` | `text` | YES | `NULL` | `CHECK (ck_rider_block_reason_not_blank)`, `CHECK (ck_rider_block_reason_only_when_blocked)` | Optional staff-provided reason; non-blank if set, and must be `NULL` when `status = 'active'`. |
| `role` | `bicycle_rental.account_role` | NO | `'rider'` | `CHECK (ck_rider_role: role = 'rider')`, `FK (fk_rider_account)` | Fixed discriminator guaranteeing exclusive `'rider'` specialization. |

* **Indexes:** `ix_rider_status` on `(status)`.
* **Triggers (`V005`):** `trg_rider_identity_immutable` (forbids changing `account_id`), `trg_rider_no_delete` (prohibits `DELETE`).

---

### 4.3 `staff` (`V004`, `V005`)

Subtype of `account` for operational and administrative personnel.

| Column | Data Type | Nullable | Default | Keys / Constraints | Description |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `account_id` | `bigint` | NO | - | `PK (pk_staff)`, `FK (fk_staff_account)` -> `account(account_id, role)` | Account identifier shared with `account`. |
| `role` | `bicycle_rental.account_role` | NO | `'staff'` | `CHECK (ck_staff_role: role = 'staff')`, `FK (fk_staff_account)` | Fixed discriminator guaranteeing exclusive `'staff'` specialization. |

* **Triggers (`V005`):** `trg_staff_identity_immutable` (forbids changing `account_id`), `trg_staff_no_delete` (prohibits `DELETE`).

---

### 4.4 `station` (`V007`)

Physical docking locations where bicycles can be picked up, returned, or transferred.

| Column | Data Type | Nullable | Default | Keys / Constraints | Description |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `station_id` | `bigint` | NO | `GENERATED ALWAYS AS IDENTITY` | `PK (station_pkey)` | Surrogate primary key identifying the station. |
| `name` | `varchar(100)` | NO | - | `CHECK (chk_station_name_address)` | Station display name (must contain non-whitespace characters). |
| `address` | `varchar(200)` | NO | - | `CHECK (chk_station_name_address)` | Street/location description (must contain non-whitespace characters). |
| `latitude` | `numeric(10,7)` | NO | - | `CHECK (chk_station_latitude: BETWEEN -90 AND 90)` | WGS-84 latitude in decimal degrees. |
| `longitude` | `numeric(10,7)` | NO | - | `CHECK (chk_station_longitude: BETWEEN -180 AND 180)` | WGS-84 longitude in decimal degrees. |
| `rental_enabled` | `boolean` | NO | - | - | Whether riders may start new rentals from this station. |
| `return_enabled` | `boolean` | NO | - | - | Whether riders or staff may complete rental returns at this station. |

* **Triggers (`V007`):** `trg_prevent_station_deletion` (prohibits `DELETE`).

---

### 4.5 `bicycle` (`V008`, `V009`, `V010`, `V012`)

Fleet inventory supertype tracking bicycle identity, type, maintenance readiness, and current physical placement.

| Column | Data Type | Nullable | Default | Keys / Constraints | Description |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `bicycle_id` | `bigint` | NO | `GENERATED ALWAYS AS IDENTITY` | `PK (bicycle_pkey)`, `UQ (uq_bicycle_bicycle_id_type)` with `bicycle_type` | Surrogate primary key identifying the bicycle. |
| `identifier` | `varchar(100)` | NO | - | `CHECK (chk_bicycle_identifier_not_blank)`, `UX (uq_bicycle_identifier)` | Immutable frame/asset code; unique on `LOWER(trim_ws(identifier))`. |
| `bicycle_type` | `bicycle_rental.bicycle_type` | NO | - | `UQ (uq_bicycle_bicycle_id_type)` with `bicycle_id` | Immutable bicycle category (`'regular'` or `'electric'`). |
| `maintenance_state` | `bicycle_rental.maintenance_state` | NO | - | - | Operational readiness (`'serviceable'` or `'unavailable_for_maintenance'`). |
| `placement` | `bicycle_rental.bicycle_placement` | NO | - | `CHECK (chk_bicycle_placement_station_not_null)`, `CHECK (chk_bicycle_placement_maintenance_not_null)` | Current custody state (`'station'`, `'active_rental'`, or `'maintenance_provider'`). |
| `current_station_id` | `bigint` | YES | `NULL` | `FK (bicycle_station_id_fkey)` -> `station(station_id)`, `CHECK (chk_bicycle_placement_station_not_null)` | Station holding the bicycle; `NOT NULL` if and only if `placement = 'station'`. |
| `current_provider_id` | `bigint` | YES | `NULL` | `FK (bicycle_provider_id_fkey)` -> `maintenance_provider(provider_id)`, `CHECK (chk_bicycle_placement_maintenance_not_null)` | Maintenance provider holding the bicycle; `NOT NULL` if and only if `placement = 'maintenance_provider'`. |

* **Indexes:** `uq_bicycle_identifier` (`UNIQUE` on `LOWER(trim_ws(identifier))`), `ix_bicycle_station` (`(current_station_id) WHERE current_station_id IS NOT NULL`), `ix_bicycle_provider` (`(current_provider_id) WHERE current_provider_id IS NOT NULL`).
* **Triggers:** `trg_bicycle_protect_immutable` (`V008`, blocks `DELETE` and changes to `bicycle_id`, `identifier`, `bicycle_type`), `trg_bicycle_check_subtype` (`V009`, deferred subtype check with `electric_bicycle`), `trg_bicycle_rental_controls` (`V010`, enforces rentability and return-enabled station rules on placement transitions), `ctrg_bicycle_rental_placement_sync` (`V012`, deferred check ensuring `placement = 'active_rental'` iff an active rental exists).

---

### 4.6 `electric_bicycle` (`V009`)

Subtype of `bicycle` storing battery charge telemetry for `'electric'` bicycles.

| Column | Data Type | Nullable | Default | Keys / Constraints | Description |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `bicycle_id` | `bigint` | NO | - | `PK (electric_bicycle_pkey)`, `FK (electric_bicycle_bicycle_id_type_fkey)` -> `bicycle(bicycle_id, bicycle_type)` | Bicycle identifier shared with `bicycle`. |
| `battery_percentage` | `smallint` | YES | `NULL` | `CHECK (chk_electric_bicycle_battery_in_range: NULL OR BETWEEN 0 AND 100)` | Latest known battery charge percentage (`0`-`100`); `>= 20` required to start a rental. |
| `bicycle_type` | `bicycle_rental.bicycle_type` | NO | - | `CHECK (chk_electric_bicycle_type_electric: bicycle_type = 'electric')`, `FK (electric_bicycle_bicycle_id_type_fkey)` | Fixed discriminator guaranteeing the parent row is `'electric'`. |

* **Triggers (`V009`):** `trg_electric_bicycle_identity_immutable` (forbids changing `bicycle_id`), `trg_electric_bicycle_check_subtype` (`DEFERRABLE INITIALLY DEFERRED`, enforces exact 1:1 presence for `'electric'` bicycles and absence for `'regular'` bicycles).

---

### 4.7 `tariff` (`V002`, `V023`)

Pricing schedules governing time-block billing for regular and electric bicycles.

| Column | Data Type | Nullable | Default | Keys / Constraints | Description |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `tariff_id` | `bigint` | NO | `GENERATED BY DEFAULT AS IDENTITY` | `PK (tariff_pkey)`, `UQ (uq_tariff_id_bicycle_type)` with `bicycle_type` | Surrogate primary key identifying the tariff version. |
| `bicycle_type` | `bicycle_rental.bicycle_type` | NO | - | `UQ (uq_tariff_id_bicycle_type)` with `tariff_id`, `UX (uq_tariff_one_active_per_type)` | Applicable bicycle category (`'regular'` or `'electric'`). |
| `price_per_block` | `numeric(12,2)` | NO | - | `CHECK (chk_tariff_values: price_per_block >= 0)` | Monetary charge per started billing block. |
| `block_length_seconds` | `integer` | NO | - | `CHECK (chk_tariff_values: block_length_seconds > 0)` | Duration of one billing block in seconds. |
| `currency` | `varchar(10)` | NO | - | `CHECK (chk_tariff_values: TRIM(currency) <> '')` | Currency code (e.g., `'PLN'`); active regular and electric tariffs must share one currency. |
| `is_active` | `boolean` | NO | `TRUE` | `UX (uq_tariff_one_active_per_type)` | Indicates the currently active tariff for `bicycle_type`. |

* **Indexes:** `uq_tariff_one_active_per_type` (`UNIQUE` on `(bicycle_type) WHERE is_active = TRUE`).
* **Triggers (`V002`, `V023`):** `trg_tariff_privileged_only` (blocks operational `INSERT`/`UPDATE`/`DELETE` unless `is_privileged_setup()` is true), `trg_tariff_active_pair_and_currency` (`DEFERRABLE INITIALLY DEFERRED`, ensures active `'regular'` and `'electric'` tariffs both exist and share the same currency).

---

### 4.8 `rental` (`V011`, `V012`, `V015`, `V016`)

Records every rider trip from pickup to completion, including an immutable snapshot of the tariff terms in effect at start.

| Column | Data Type | Nullable | Default | Keys / Constraints | Description |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `rental_id` | `bigint` | NO | `GENERATED ALWAYS AS IDENTITY` | `PK (pk_rental)`, `UQ (uq_rental_id_bicycle)`, `UQ (uq_rental_payment_snapshot)` | Surrogate primary key identifying the rental. |
| `rider_id` | `bigint` | NO | - | `FK (fk_rental_rider)` -> `rider(account_id)`, `UQ (uq_rental_payment_snapshot)`, `UX (ux_rental_active_rider)` | Account ID of the renting rider. |
| `bicycle_id` | `bigint` | NO | - | `FK (fk_rental_bicycle)` -> `bicycle(bicycle_id)`, `FK (fk_rental_bicycle_type)`, `UQ (uq_rental_id_bicycle)`, `UX (ux_rental_active_bicycle)` | Rented bicycle ID. |
| `pickup_station_id` | `bigint` | NO | - | `FK (fk_rental_pickup_station)` -> `station(station_id)` | Station from which the bicycle was picked up. |
| `return_station_id` | `bigint` | YES | `NULL` | `FK (fk_rental_return_station)` -> `station(station_id)`, `CHECK (ck_rental_state_fields_consistency)` | Station where the bicycle was returned; `NOT NULL` iff `end_time IS NOT NULL`. |
| `tariff_id` | `bigint` | NO | - | `FK (fk_rental_tariff)` -> `tariff(tariff_id)`, `FK (fk_rental_tariff_type)` -> `tariff(tariff_id, bicycle_type)` | Tariff active when the rental began. |
| `start_time` | `timestamptz` | NO | `clock_timestamp()` | `CHECK (ck_rental_staff_return_and_time_order)` | Immutable server timestamp when the rental started. |
| `end_time` | `timestamptz` | YES | `NULL` | `CHECK (ck_rental_state_fields_consistency)`, `CHECK (ck_rental_staff_return_and_time_order)` | Server timestamp when the rental ended (`>= start_time`); `NULL` while active. |
| `captured_price_per_block` | `numeric(12,2)` | NO | - | `CHECK (ck_rental_pricing_snapshot_valid: >= 0)` | Immutable snapshot of `tariff.price_per_block` at rental start. |
| `captured_block_length_seconds` | `integer` | NO | - | `CHECK (ck_rental_pricing_snapshot_valid: > 0)` | Immutable snapshot of `tariff.block_length_seconds` at rental start. |
| `captured_currency` | `varchar` | NO | - | `CHECK (ck_rental_pricing_snapshot_valid: trim_ws <> '')`, `UQ (uq_rental_payment_snapshot)` | Immutable snapshot of `tariff.currency` at rental start. |
| `final_charge` | `numeric(12,2)` | YES | `NULL` | `CHECK (ck_rental_state_fields_consistency)`, `CHECK (ck_rental_pricing_snapshot_valid: NULL OR >= 0)`, `UQ (uq_rental_payment_snapshot)` | Total calculated fee at return (`0.00` for zero-duration); `NOT NULL` iff `end_time IS NOT NULL`. |
| `returned_by_staff_id` | `bigint` | YES | `NULL` | `FK (fk_rental_returned_by_staff)` -> `staff(account_id)`, `CHECK (ck_rental_staff_return_and_time_order)` | Staff account ID if returned via staff assistance; `NULL` for rider self-returns or active rentals. |
| `bicycle_type` | `bicycle_rental.bicycle_type` | NO | - | `FK (fk_rental_bicycle_type)`, `FK (fk_rental_tariff_type)` | Denormalized type guaranteeing the bicycle and tariff share the same `bicycle_type`. |

* **Indexes:** `ux_rental_active_rider` (`UNIQUE` on `(rider_id) WHERE end_time IS NULL`), `ux_rental_active_bicycle` (`UNIQUE` on `(bicycle_id) WHERE end_time IS NULL`), `ix_rental_rider_start_time` on `(rider_id, start_time DESC)`, `ix_rental_bicycle_start_time` on `(bicycle_id, start_time DESC)`, `ix_rental_completed_station_pair` on `(pickup_station_id, return_station_id) WHERE end_time IS NOT NULL`.
* **Triggers (`V012`, `V016`):** `trg_rental_before_insert` (verifies active rider and active tariff snapshot), `trg_rental_before_update` (protects start fields and makes completed return fields immutable), `trg_rental_no_delete` (blocks operational `DELETE`), `ctrg_rental_bicycle_placement_sync` (deferred placement sync with `bicycle`).

---

### 4.9 `payment` (`V011`, `V012`, `V016`)

Settlement record for a completed rental with a positive `final_charge` (at most one payment per rental).

| Column | Data Type | Nullable | Default | Keys / Constraints | Description |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `payment_id` | `bigint` | NO | `GENERATED ALWAYS AS IDENTITY` | `PK (pk_payment)` | Surrogate primary key identifying the payment. |
| `rental_id` | `bigint` | NO | - | `UQ (uq_payment_rental_id)`, `FK (fk_payment_rental)` -> `rental(rental_id)`, `FK (fk_payment_rental_snapshot)` | Completed rental being settled (1:0..1 with `rental`). |
| `rider_id` | `bigint` | NO | - | `FK (fk_payment_rider)` -> `rider(account_id)`, `FK (fk_payment_rental_snapshot)` | Owning rider of the rental. |
| `amount` | `numeric(12,2)` | NO | - | `CHECK (ck_payment_amount_and_currency: amount > 0)`, `FK (fk_payment_rental_snapshot)` | Positive payment amount matching `rental.final_charge`. |
| `currency` | `varchar` | NO | - | `CHECK (ck_payment_amount_and_currency: trim_ws(currency) <> '')`, `FK (fk_payment_rental_snapshot)` | Currency matching `rental.captured_currency`. |
| `status` | `bicycle_rental.payment_status` | NO | `'pending'` | - | Payment settlement state (`'pending'`, `'successful'`, or `'failed'`). |
| `created_at` | `timestamptz` | NO | `clock_timestamp()` | `CHECK (ck_payment_updated_after_created)` | Timestamp when the payment request was created. |
| `updated_at` | `timestamptz` | NO | `clock_timestamp()` | `CHECK (ck_payment_updated_after_created: updated_at >= created_at)` | Timestamp of the last status update. |
| `payment_reference` | `uuid` | NO | `gen_random_uuid()` | `UQ (uq_payment_reference)` (`V016`) | Idempotency/correlation UUID passed to the payment simulator and confirmation adapter. |

* **Indexes:** `ix_payment_rider_created_at` on `(rider_id, created_at DESC)`.
* **Triggers (`V012`, `V016`):** `trg_payment_before_insert` (enforces `status = 'pending'` operationally), `trg_payment_before_update` (protects immutable fields, restricts transitions to `pending -> successful | failed` via the trusted adapter setting `bicycle_rental.payment_adapter = 'on'`, updates `updated_at`), `trg_payment_no_delete` (blocks operational `DELETE`).

---

### 4.10 `payment_simulator_scenario` (`V016`)

Internal test/configuration table controlling how the payment simulator behaves for a given rental.

| Column | Data Type | Nullable | Default | Keys / Constraints | Description |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `rental_id` | `bigint` | NO | - | `PK (payment_simulator_scenario_pkey)`, `FK` -> `rental(rental_id)` | Rental whose payment submissions follow the configured scenario (defaults to `'success'` when absent). |
| `scenario` | `bicycle_rental.simulator_scenario` | NO | - | - | Simulated gateway behavior (`'success'`, `'failure'`, `'success_lost_response'`, `'unavailable'`). |

* **Triggers (`V016`):** `trg_simulator_scenario_privileged` (blocks `INSERT`, `UPDATE`, and `DELETE` unless `is_privileged_setup()` is true).

---

### 4.11 `payment_simulator_record` (`V016`)

Internal durable ledger of settled simulator outcomes keyed by `payment_reference`, enabling safe retry recovery after lost responses or confirmation failures (`V017`).

| Column | Data Type | Nullable | Default | Keys / Constraints | Description |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `payment_reference` | `uuid` | NO | - | `PK (payment_simulator_record_pkey)` | Unique payment reference processed by the simulator. |
| `rental_id` | `bigint` | NO | - | `FK` -> `rental(rental_id)` | Rental associated with the simulated settlement. |
| `amount` | `numeric(12,2)` | NO | - | - | Amount settled in the simulator. |
| `currency` | `varchar` | NO | - | - | Currency settled in the simulator. |
| `outcome` | `bicycle_rental.payment_status` | NO | - | `CHECK (ck_simulator_record_outcome: outcome IN ('successful', 'failed'))` | Definitive terminal outcome produced by the simulator. |
| `response_delivered` | `boolean` | NO | - | - | `false` on initial `'success_lost_response'`; flips to `true` once a retry delivers the outcome. |
| `created_at` | `timestamptz` | NO | `clock_timestamp()` | - | Timestamp when the simulator recorded the settlement. |

* **Triggers (`V016`):** `trg_simulator_record_guard` (blocks `DELETE` outside `is_privileged_setup()`; forbids updates to all columns except `response_delivered` transitioning from `false` to `true`).

---

### 4.12 `payment_event` (`V016`)

Append-only lifecycle log of payment requests, simulator submission attempts, unconfirmed responses, and final confirmations.

| Column | Data Type | Nullable | Default | Keys / Constraints | Description |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `event_id` | `bigint` | NO | `GENERATED ALWAYS AS IDENTITY` | `PK (pk_payment_event)` | Surrogate primary key ordering payment events. |
| `payment_id` | `bigint` | NO | - | `FK (fk_payment_event_payment)` -> `payment(payment_id)` | Parent payment record. |
| `actor_id` | `bigint` | YES | `NULL` | `FK (fk_payment_event_actor)` -> `account(account_id)` | Initiating account ID (`NULL` for system confirmation callbacks). |
| `event_type` | `bicycle_rental.payment_event_type` | NO | - | - | Type of lifecycle event (`'requested'`, `'submission_attempted'`, etc.). |
| `previous_status` | `bicycle_rental.payment_status` | YES | `NULL` | - | Payment status prior to the event (`NULL` on initial `'requested'`). |
| `new_status` | `bicycle_rental.payment_status` | NO | - | - | Payment status after the event. |
| `created_at` | `timestamptz` | NO | `clock_timestamp()` | - | Timestamp when the event was logged. |

* **Indexes:** `ix_payment_event_payment` on `(payment_id, event_id)`.
* **Triggers (`V016`):** `trg_payment_event_append_only` (blocks `UPDATE` and `DELETE` unless `is_privileged_setup()` is true).

---

### 4.13 `maintenance_provider` (`V008`)

External workshops or service partners to which bicycles and maintenance jobs may be assigned.

| Column | Data Type | Nullable | Default | Keys / Constraints | Description |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `provider_id` | `bigint` | NO | `GENERATED ALWAYS AS IDENTITY` | `PK (maintenance_provider_pkey)` | Surrogate primary key identifying the provider. |
| `name` | `varchar(100)` | NO | - | `CHECK (chk_provider_name_not_blank)` | Provider business name (must contain non-whitespace characters). |
| `contact_email` | `text` | YES | `NULL` | - | Optional contact email address. |
| `contact_phone` | `text` | YES | `NULL` | - | Optional contact phone number. |
| `is_active` | `boolean` | NO | `true` | - | Only active providers may receive new bicycle handovers or job assignments. |

* **Triggers (`V008`):** `trg_maintenance_provider_no_delete` (prohibits `DELETE`).

---

### 4.14 `fault_report` (`V018`, `V019`, `V026`, `V028`)

Defect reports submitted by riders or staff against a bicycle, optionally linked to a rental and/or maintenance job.

| Column | Data Type | Nullable | Default | Keys / Constraints | Description |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `report_id` | `bigint` | NO | `GENERATED ALWAYS AS IDENTITY` | `PK (pk_fault_report)` | Surrogate primary key identifying the fault report. |
| `bicycle_id` | `bigint` | NO | - | `FK (fk_fault_report_bicycle)` -> `bicycle(bicycle_id)`, composite FKs | Bicycle on which the fault was observed. |
| `reported_by_account_id` | `bigint` | NO | - | `FK (fk_fault_report_reported_by)` -> `account(account_id)` | Authenticated rider or staff account that submitted the report. |
| `rental_id` | `bigint` | YES | `NULL` | `FK (fk_fault_report_rental)` -> `rental(rental_id)`, `FK (fk_fault_report_rental_bicycle)` -> `rental(rental_id, bicycle_id)` | Optional rental context; composite FK guarantees the rental belongs to `bicycle_id`. |
| `maintenance_job_id` | `bigint` | YES | `NULL` | `FK (fk_fault_report_job)` -> `maintenance_job(job_id)`, `FK (fk_fault_report_job_bicycle)` -> `maintenance_job(job_id, bicycle_id)` | Optional maintenance job investigating this fault; composite FK guarantees the job belongs to `bicycle_id`. |
| `category` | `bicycle_rental.fault_category` | NO | - | - | Affected bicycle subsystem (`'brakes'`, `'tyres'`, `'drivetrain'`, `'battery'`, `'electrical'`, `'other'`). |
| `severity` | `bicycle_rental.fault_severity` | NO | - | - | Severity level (`'minor'`, `'major'`, `'critical'`). |
| `description` | `text` | NO | - | `CHECK (ck_fault_report_description_not_blank)` | Detailed fault description (non-blank; redacted from audit detail diffs in `V028`). |
| `status` | `bicycle_rental.fault_status` | NO | `'open'` | `CHECK (ck_fault_report_resolved_at_iff_resolved)` | Review status (`'open'`, `'resolved'`, or `'rejected'`). |
| `reported_at` | `timestamptz` | NO | `clock_timestamp()` | `CHECK (ck_fault_report_time_order)` | Immutable server timestamp when the report was submitted. |
| `resolved_at` | `timestamptz` | YES | `NULL` | `CHECK (ck_fault_report_resolved_at_iff_resolved)`, `CHECK (ck_fault_report_time_order: >= reported_at)` | Timestamp when resolved; `NOT NULL` if and only if `status = 'resolved'`. |

* **Indexes:** `ix_fault_report_bicycle_status` on `(bicycle_id, status)`, `ix_fault_report_status_reported_at` on `(status, reported_at DESC)`, `ix_fault_report_maintenance_job` on `(maintenance_job_id) WHERE maintenance_job_id IS NOT NULL`, `ix_fault_report_reported_by` on `(reported_by_account_id, reported_at DESC)`.
* **Triggers (`V019`, `V026`, `V028`):** `trg_fault_report_before_insert` (requires initial `'open'` status and ensures riders only link their own rentals), `trg_fault_report_before_update` (protects immutable report attributes and locks terminal `'resolved'`/`'rejected'` rows), `trg_fault_report_no_delete` (forbids operational `DELETE`), `trg_audit_fault_report_mutation` (writes staff audit records).

---

### 4.15 `maintenance_job` (`V018`, `V019`, `V026`, `V028`)

Work orders tracking maintenance lifecycle, assignment, and resolution for a bicycle (at most one `'open'` or `'in_progress'` job per bicycle).

| Column | Data Type | Nullable | Default | Keys / Constraints | Description |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `job_id` | `bigint` | NO | `GENERATED ALWAYS AS IDENTITY` | `PK (pk_maintenance_job)`, `UQ (uq_maintenance_job_id_bicycle)` with `bicycle_id` | Surrogate primary key identifying the maintenance job. |
| `bicycle_id` | `bigint` | NO | - | `FK (fk_maintenance_job_bicycle)` -> `bicycle(bicycle_id)`, `UQ (uq_maintenance_job_id_bicycle)`, `UX (ux_maintenance_job_one_active_per_bicycle)` | Bicycle undergoing maintenance. |
| `provider_id` | `bigint` | YES | `NULL` | `FK (fk_maintenance_job_provider)` -> `maintenance_provider(provider_id)` | Optional external maintenance provider assigned to the job. |
| `assigned_staff_id` | `bigint` | YES | `NULL` | `FK (fk_maintenance_job_assigned_staff)` -> `staff(account_id)` | Optional staff member responsible for overseeing the job. |
| `status` | `bicycle_rental.maintenance_job_status` | NO | `'open'` | `CHECK (ck_maintenance_job_status_started_at)`, `CHECK (ck_maintenance_job_closed_at_iff_terminal)`, `CHECK (ck_maintenance_job_resolution_iff_terminal)` | Job workflow state (`'open'`, `'in_progress'`, `'completed'`, `'cancelled'`). |
| `opened_at` | `timestamptz` | NO | `clock_timestamp()` | `CHECK (ck_maintenance_job_time_order)` | Immutable server timestamp when the job was opened. |
| `started_at` | `timestamptz` | YES | `NULL` | `CHECK (ck_maintenance_job_status_started_at)`, `CHECK (ck_maintenance_job_time_order: >= opened_at)` | Timestamp when work started (`NULL` when `'open'`, `NOT NULL` when `'in_progress'`). |
| `closed_at` | `timestamptz` | YES | `NULL` | `CHECK (ck_maintenance_job_closed_at_iff_terminal)`, `CHECK (ck_maintenance_job_time_order)` | Terminal close timestamp (`>= opened_at` and `>= started_at`); `NOT NULL` iff `'completed'` or `'cancelled'`. |
| `resolution` | `text` | YES | `NULL` | `CHECK (ck_maintenance_job_resolution_iff_terminal)` | Closing summary (redacted from audit detail diffs in `V028`); non-blank iff `'completed'` or `'cancelled'`. |

* **Indexes:** `ux_maintenance_job_one_active_per_bicycle` (`UNIQUE` on `(bicycle_id) WHERE status IN ('open', 'in_progress')`), `ix_maintenance_job_bicycle_opened_at` on `(bicycle_id, opened_at DESC)`, `ix_maintenance_job_provider_status` on `(provider_id, status) WHERE provider_id IS NOT NULL`, `ix_maintenance_job_assigned_staff_status` on `(assigned_staff_id, status) WHERE assigned_staff_id IS NOT NULL`.
* **Triggers (`V019`, `V026`, `V028`):** `trg_maintenance_job_before_insert`, `trg_maintenance_job_before_update` (protects immutable timestamps/keys, blocks terminal edits and `in_progress -> open`, requires active provider on assignment, verifies all child tasks are completed before `'completed'`, enforces `closed_at >= MAX(task.completed_at)`), `trg_maintenance_job_no_delete`, `trg_audit_maintenance_job_mutation`.

---

### 4.16 `maintenance_task` (`V018`, `V019`, `V026`, `V028`)

Ordered checklist items belonging to a `maintenance_job`.

| Column | Data Type | Nullable | Default | Keys / Constraints | Description |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `maintenance_job_id` | `bigint` | NO | - | `PK (pk_maintenance_task)`, `FK (fk_maintenance_task_job)` -> `maintenance_job(job_id)` | Parent maintenance job ID. |
| `task_no` | `integer` | NO | - | `PK (pk_maintenance_task)`, `CHECK (ck_maintenance_task_no_positive: task_no > 0)` | 1-based task sequence number within the job. |
| `task_type` | `bicycle_rental.maintenance_task_type` | NO | - | - | Work category (`'inspection'`, `'repair'`, `'battery_check'`, `'test'`). |
| `description` | `text` | NO | - | `CHECK (ck_maintenance_task_description_not_blank)` | Task instructions/scope (non-blank; redacted from audit detail diffs in `V028`). |
| `outcome` | `text` | YES | `NULL` | `CHECK (ck_maintenance_task_completion_pair)` | Result notes recorded upon completion (non-blank iff `completed_at IS NOT NULL`; redacted in `V028`). |
| `completed_at` | `timestamptz` | YES | `NULL` | `CHECK (ck_maintenance_task_completion_pair)` | Completion timestamp within parent job lifetime; `NOT NULL` iff `outcome` is present. |

* **Triggers (`V019`, `V026`, `V028`):** `trg_maintenance_task_guard` (blocks mutations when parent job is terminal, forbids deleting or modifying completed tasks, protects `maintenance_job_id`/`task_no`/`task_type`/`description`, enforces `completed_at` within parent job lifetime), `trg_audit_maintenance_task_mutation`.

---

### 4.17 `bicycle_transfer` (`V021`, `V024`)

Immutable append-only log of staff-executed bicycle relocations between stations.

| Column | Data Type | Nullable | Default | Keys / Constraints | Description |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `transfer_id` | `bigint` | NO | `GENERATED ALWAYS AS IDENTITY` | `PK (pk_bicycle_transfer)` | Surrogate primary key identifying the transfer event. |
| `bicycle_id` | `bigint` | NO | - | `FK (fk_bicycle_transfer_bicycle)` -> `bicycle(bicycle_id)` | Transferred bicycle ID. |
| `from_station_id` | `bigint` | NO | - | `FK (fk_bicycle_transfer_from_station)` -> `station(station_id)`, `CHECK (ck_bicycle_transfer_distinct_stations)` | Origin station ID (`<> to_station_id`). |
| `to_station_id` | `bigint` | NO | - | `FK (fk_bicycle_transfer_to_station)` -> `station(station_id)`, `CHECK (ck_bicycle_transfer_distinct_stations)` | Destination station ID (`<> from_station_id`). |
| `performed_by_staff_id` | `bigint` | NO | - | `FK (fk_bicycle_transfer_staff)` -> `staff(account_id)` | Staff account ID that performed the transfer. |
| `transferred_at` | `timestamptz` | NO | `clock_timestamp()` | - | Timestamp when the transfer occurred. |
| `reason` | `varchar(500)` | YES | `NULL` | `CHECK (ck_bicycle_transfer_reason_not_blank)` | Optional rebalancing/operational note (non-blank if supplied). |

* **Indexes:** `ix_bicycle_transfer_bicycle_time` on `(bicycle_id, transferred_at, transfer_id)`.
* **Triggers (`V021`, `V024`):** `trg_bicycle_transfer_immutable` (blocks `UPDATE`, and blocks `DELETE` unless `is_privileged_reset()` is true for 36-month retention purges), `trg_bicycle_transfer_check_source` (verifies `bicycle.placement = 'station'` and `current_station_id = from_station_id` on `INSERT`).

---

### 4.18 `audit_entry` (`V002`, `V006`, `V023`, `V025`, `V026`, `V027`, `V028`)

Append-only header record for every audited staff operation. Each `audit_entry` must have at least one child `audit_detail` row at transaction commit.

| Column | Data Type | Nullable | Default | Keys / Constraints | Description |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `audit_id` | `bigint` | NO | `GENERATED ALWAYS AS IDENTITY` | `PK (audit_entry_pkey)` | Surrogate primary key identifying the audit event. |
| `staff_id` | `bigint` | NO | - | `FK (fk_audit_entry_staff)` -> `staff(account_id)` (`V006`) | Staff account ID that performed the audited operation. |
| `action_type` | `bicycle_rental.audit_action_type` | NO | - | - | High-level audited action enum (`V002` + `V027`). |
| `primary_record_type` | `bicycle_rental.audit_record_type` | NO | - | - | Logical type of the primary target entity (`V002` + `V027`). |
| `primary_record_id` | `bigint` | NO | - | - | Primary key of the target entity (validated by `validate_audit_record_reference`). |
| `created_at` | `timestamptz` | NO | `CURRENT_TIMESTAMP` | - | Timestamp when the audit entry was recorded. |
| `operation_type` | `text` | NO | `coalesce(nullif(current_setting('bicycle_rental.audit_operation_type', true), ''), 'legacy')` | `CHECK (chk_audit_entry_operation_type_nonblank)` (`V025`) | Fine-grained operation label populated from GUC context or defaulting to `'legacy'`. |

* **Indexes:** `idx_audit_entry_created_at` (`(created_at DESC)`), `idx_audit_entry_staff_created_at` (`(staff_id, created_at DESC)`), `idx_audit_entry_action_created_at` (`(action_type, created_at DESC)`), `idx_audit_entry_primary_record` (`(primary_record_type, primary_record_id, created_at DESC)`), `idx_audit_entry_operation_created_at` (`(operation_type, created_at DESC, audit_id DESC)`, `V025`), `idx_audit_entry_created_at_id` (`(created_at DESC, audit_id DESC)`, `V026`), `idx_audit_entry_staff_action_created_at` (`(staff_id, action_type, created_at DESC)`, `V026`).
* **Triggers (`V002`, `V023`):** `trg_audit_entry_append_only` (prohibits `UPDATE` and `DELETE` unless `is_privileged_reset()` is true), `trg_audit_entry_require_details` (`DEFERRABLE INITIALLY DEFERRED`, requires `>= 1` `audit_detail` row at commit).

---

### 4.19 `audit_detail` (`V002`, `V023`, `V026`, `V027`, `V028`)

Append-only field-level change items belonging to an `audit_entry`.

| Column | Data Type | Nullable | Default | Keys / Constraints | Description |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `audit_id` | `bigint` | NO | - | `PK (audit_detail_pkey)`, `FK (audit_detail_audit_id_fkey)` -> `audit_entry(audit_id)` | Parent audit entry ID. |
| `detail_no` | `integer` | NO | - | `PK (audit_detail_pkey)`, `CHECK (chk_audit_detail_no_positive: detail_no > 0)` | 1-based item sequence number within the audit entry. |
| `subject_record_type` | `bicycle_rental.audit_record_type` | NO | - | - | Logical entity type of the changed field (`V002` + `V027`). |
| `subject_record_id` | `bigint` | NO | - | - | Primary key of the changed entity (validated by `validate_audit_record_reference`). |
| `field_name` | `varchar(100)` | NO | - | `CHECK (chk_audit_detail_field_nonblank)`, `CHECK (chk_audit_detail_no_secrets)` | Name of the changed attribute (or `task[<no>].<field>` in `V028`); rejects secret field names (`password`, `password_hash`, `token`, `session_token`, `secret`). |
| `previous_value` | `jsonb` | YES | `NULL` | - | JSONB representation of the prior field value (`NULL` on creation). |
| `new_value` | `jsonb` | YES | `NULL` | - | JSONB representation of the new field value (`NULL` when cleared). |

* **Indexes:** `idx_audit_detail_subject_record` on `(subject_record_type, subject_record_id, audit_id)` (`V026`).
* **Triggers (`V002`, `V023`):** `trg_audit_detail_append_only` (prohibits `UPDATE` and `DELETE` unless `is_privileged_reset()` is true).