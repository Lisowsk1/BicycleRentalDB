# Demonstration queries

[db/seeds/demo_queries.sql](../db/seeds/demo_queries.sql) is a runnable walk-through of the major workflows of the Bicycle Rental database. It calls the operation functions the same way the application does, as the `bicycle_app` role, and shows what each workflow returns and which business rules reject invalid requests.

The script contains the expected result of every step as a comment right below the query, so you can compare what you see with what is documented.

You do not need to create a login for the application role. The script uses `SET ROLE bicycle_app`, which is available to the superuser. See [Access control](access-control.md) if you want a real login for that role.

## Run all queries

Run the commands from the project folder that contains `compose.yml`.

```powershell
Get-Content -Raw db/seeds/demo_queries.sql | docker compose exec -T db sh -c 'psql --username=$POSTGRES_USER --dbname=$POSTGRES_DB --set=ON_ERROR_STOP=1'
```

The script prints a label such as `>> 3.5 Return the bicycle ...` before every step, then the result table. It stops at the first error, and on success the last line is:

```
>> Done. All demonstration queries ran.
```

## What the script does

| Section | Workflow | Main functions |
| --- | --- | --- |
| 1 | Sign-in and rider profile lookup | `authenticate_account`, `get_account`, `list_riders` |
| 2 | Station availability, active tariffs, and the staff bicycle lookup | `get_station_availability`, `get_active_tariffs`, `list_bicycles` |
| 3 | Rental lifecycle: check, start, return (also repeated), history | `check_rental_eligibility`, `start_rental`, `get_rental`, `get_active_rental`, `return_rental`, `get_rental_history` |
| 4 | Simulated payment flow, idempotent resubmission, recovery of an uncertain payment | `request_payment`, `CALL submit_payment`, `get_rental_payment`, `list_rider_payments` |
| 5 | Staff operations: blocking, staff-assisted return, station transfer, movement history | `block_rider`, `unblock_rider`, `search_active_rentals`, `staff_return_rental`, `transfer_bicycle`, `get_bicycle_movement_history` |
| 6 | Fault report, maintenance job with tasks, handover and return | `submit_fault_report`, `handover_to_maintenance`, `open_maintenance_job`, `add_maintenance_task`, `complete_maintenance_task`, `complete_maintenance_job`, `review_fault_report`, `return_from_maintenance` |
| 7 | Usage statistics and the audit log | `get_usage_statistics`, `get_station_pair_statistics`, `list_audit_entries`, `list_audit_entries_with_details` |
| 8 | Business-rule rejections | Every statement must fail with the stated error (see below) |

Staff operations on a bicycle take its numeric id, but staff know it by the identifier on the frame. Steps 2.4 to 2.6 show `list_bicycles`, which lists the fleet and finds a bicycle by identifier, station or type; the script takes the bicycle ids for the later sections from it.

The sections build on each other (the payment in section 4 is for the rental returned in section 3), so run the whole script rather than single steps.

## Expected rejections (section 8)

Each statement in section 8 runs through a helper, `pg_temp.expect_error`, which executes it, requires it to fail with the listed SQLSTATE, and prints the error message. A statement that succeeds, or fails with a different code, stops the script.

| Step | What is attempted | SQLSTATE | Rule |
| --- | --- | --- | --- |
| 8.1 | A blocked rider starts a rental | `55000` | Blocked riders cannot rent |
| 8.2 | A rider with an active rental starts a second one | `55000` | One active rental per rider |
| 8.3 | An already rented bicycle is rented again | `55000` | One active rental per bicycle |
| 8.4 | A bicycle at a station with rentals disabled is rented | `55000` | The pickup station must allow rentals |
| 8.5 | An electric bicycle below 20 percent battery is rented | `55000` | Minimum battery level |
| 8.6 | The electric tariff is passed for a regular bicycle | `22023` | Pricing terms must match the bicycle |
| 8.7 | A bicycle is returned to a station that does not accept returns | `55000` | The return station must allow returns |
| 8.8 | A rider returns another rider's rental | `P0002` | Reported as not found, so it does not reveal that the rental exists |
| 8.9 | A rider calls a staff-only function (`list_riders`, `list_bicycles`) | `42501` | Staff-only operation |
| 8.10 | A transfer starts at a station where the bicycle is not | `55000` | The source must be the current station |
| 8.11 | A handover to an archived maintenance provider | `22023` | The provider must be active |
| 8.12 | A rider is registered with an existing email in another letter case | `23505` | Emails are unique, ignoring case |
| 8.13 | `bicycle_app` reads or deletes table rows, or provisions staff | `42501` | The application role has no table access and cannot provision staff |
| 8.14 | The superuser deletes or updates an audit entry, or deletes a rental | `P0001` / `23000` | Audit entries are append-only and rentals cannot be deleted |

Step 8.14 runs after `RESET ROLE`: even a superuser cannot change the history, because triggers reject it.

## If something fails

- **`schema "bicycle_rental" does not exist` or `function ... does not exist`:** the migrations have not been applied. Run `docker compose run --rm flyway migrate`.
- **Empty ids, or errors about NULL arguments in the first steps:** the demo seed has not been loaded. Run it as described in README step 7.
- **`role "bicycle_app" does not exist`:** migration `V022` has not been applied.
- **`function bicycle_rental.list_bicycles(...) does not exist`:** migration `V031` has not been applied.
- **`permission denied to set role "bicycle_app"`:** you are connected as a login that is neither a superuser nor a member of `bicycle_app`. Use `POSTGRES_USER`.
- **`expected SQLSTATE ... but ...` in section 8:** a business rule did not behave as documented, for example because the demo data was changed by hand. Rebuild the database with the commands in the README's "Fast way to run demo queries".
