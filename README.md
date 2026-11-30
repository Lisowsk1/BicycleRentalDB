# Bicycle Rental

A PostgreSQL 18 database project using Docker and Flyway for a bicycle sharing system. The migrations (`V001`-`V030`) create the `bicycle_rental` schema: accounts and riders, stations and bicycles, rentals and simulated payments, fault reports and maintenance, bicycle transfers, an audit log, and the application and setup roles. All functionality is exposed as database functions. Everyone runs their own database; Git shares the SQL changes.

The commands below use **PowerShell**. Run them from the project folder containing [compose.yml](compose.yml). Replace anything in `<angle-brackets>` with your own value before running a command.

## Fast way to run demo queries

With Docker running and `.env` created (steps 1-3 below), these commands build the complete database from scratch, load the demo data, and run every demonstration query. **The first command permanently deletes your local database data.**

```powershell
docker compose down --volumes
docker compose up -d --wait --wait-timeout 120 db
docker compose run --rm flyway migrate
Get-Content -Raw db/seeds/demo_seed.sql | docker compose exec -T db sh -c 'psql --username=$POSTGRES_USER --dbname=$POSTGRES_DB --set=ON_ERROR_STOP=1'
Get-Content -Raw db/seeds/demo_queries.sql | docker compose exec -T db sh -c 'psql --username=$POSTGRES_USER --dbname=$POSTGRES_DB --set=ON_ERROR_STOP=1'
```

The last command ends with `>> Done. All demonstration queries ran.` On Linux or macOS, replace `Get-Content -Raw <file> | docker compose ...` with `docker compose ... < <file>`. Steps 5, 7, 8 and 9 below explain each part.

## First start

### 1. Install the tools

Install **Git** and **Docker Desktop**. Open Docker Desktop, select Linux containers if needed, and wait for it to finish starting. Then open a new terminal and check:

```powershell
git --version
docker --version
docker compose version
docker info
```

`docker info` must show a **Server** section without an error before you continue. `docker --version` only checks the client; Docker Desktop's window being open does not mean its Linux engine is ready. If the server check fails, see [Troubleshooting](#troubleshooting-and-local-reset).

You do not need to install PostgreSQL or Flyway separately.

### 2. Get the project

Accept the owner's GitHub invitation, then copy the repository's clone URL from its **Code** button:

```powershell
git clone <repository-url> BicycleRentalDB
cd BicycleRentalDB
```

If you already have the project, open its folder and skip cloning. The owner can find publishing and invitation instructions in [CONTRIBUTING.md](CONTRIBUTING.md).

### 3. Create your local settings

Copy the shared template once. Skip this command if you already have `.env`:

```powershell
Copy-Item .env.example .env
```

Open `.env` in your editor. Keep these defaults and replace the password with one of your own:

```dotenv
POSTGRES_DB=bicycle_rental
POSTGRES_USER=bicycle_rental
POSTGRES_PASSWORD=replace_with_your_local_password
POSTGRES_PORT=5432
```

[.env.example](.env.example) is the shared blank instruction card. `.env` is your private filled-in copy, ignored by Git. Each friend can choose a different password because each database is separate. These are database credentials, not your GitHub login.

### 4. Start the database

```powershell
docker compose config --quiet
docker compose up -d --wait --wait-timeout 120 db
```

The first command produces no output when the configuration is valid. The second downloads PostgreSQL if needed and waits until it is ready. Stop and fix any error before continuing.

### 5. Apply the SQL migrations

A migration is a numbered SQL file that records a database change. Flyway applies new files in order and remembers which ones have run.

```powershell
docker compose run --rm flyway migrate
docker compose run --rm flyway validate
docker compose run --rm flyway info
```

All three commands should finish successfully. `flyway info` should list versions `001` through `030` as **Success**, with no pending migrations (plus any newer migrations the team adds after `030`). Flyway stores its history in `public.flyway_schema_history`; project tables are in `bicycle_rental`.

| Versions | What they add |
| --- | --- |
| `001`-`003` | Schema, tariff and audit tables, the two initial tariffs |
| `004`-`006` | Accounts: rider and staff tables, integrity triggers, registration, sign-in, blocking |
| `007`-`010` | Stations and bicycles (regular and electric), station management operations |
| `011`-`017` | Rentals and payments: tables, triggers, sample data, rental operations, simulated payment processing |
| `018`-`020` | Fault reports and maintenance: tables, triggers, operations |
| `021` | Bicycle transfers between stations and the movement history |
| `022`-`024` | Access control: `bicycle_app` and `bicycle_setup` roles, hardened setup guard, remaining operations (tariffs, retention purge, reset) |
| `025`-`030` | Audit completion and routine privilege clean-up |

### 6. Open the database

You can use the included `psql` terminal:

```powershell
docker compose exec db sh -c 'psql --username=$POSTGRES_USER --dbname=$POSTGRES_DB'
```

Type `\dn` to list schemas and `\dt bicycle_rental.*` to list project tables. You should see 19 tables, among them `account`, `bicycle`, `rental`, `payment`, `tariff`, and `audit_entry`. Check the seed data with:

```sql
SELECT bicycle_type, price_per_block, block_length_seconds, currency
FROM bicycle_rental.tariff
ORDER BY bicycle_type;
```

Expect two tariffs: regular at `2.50` PLN and electric at `4.50` PLN, both per `900` seconds. Type `\q` to exit.

Alternatively, connect from a database client such as pgAdmin or DBeaver:

| Connection field | Value |
| --- | --- |
| Host | `127.0.0.1` |
| Port | Your `POSTGRES_PORT`, normally `5432` |
| Database | Your `POSTGRES_DB` |
| Username | Your `POSTGRES_USER` |
| Password | Your `POSTGRES_PASSWORD` |
| Project schema | `bicycle_rental` |

### 7. Load the demo dataset

The migrations include a small baseline (two tariffs, `Central Station`, `Market Square`, rider Jan Kowalski, two bicycles, and two rentals). [db/seeds/demo_seed.sql](db/seeds/demo_seed.sql) adds a fuller dataset on top of it, created through the same operation functions the application uses:

```powershell
Get-Content -Raw db/seeds/demo_seed.sql | docker compose exec -T db sh -c 'psql --username=$POSTGRES_USER --dbname=$POSTGRES_DB --set=ON_ERROR_STOP=1'
```

The output ends with `BEGIN`, `SET`, `SET`, `DO`, `COMMIT` and two small tables: `pending | t` (a payment whose result is uncertain) and `failed | f` (a failed payment). Running the seed again is safe: it prints `Demo seed already applied; skipping.` and changes nothing. It must run as the `POSTGRES_USER` login (a superuser) or a `bicycle_setup` login, because it uses the privileged setup path.

After seeding there are 6 accounts, 5 stations, and 10 bicycles.

These passwords are fixed and public. Use the demo seed only on a local or throwaway database. Check the result with:

```sql
SELECT account_id, email, role FROM bicycle_rental.account ORDER BY account_id;
```

### 8. Application and setup roles

The migrations create two roles that cannot log in by themselves. [Access control](docs/access-control.md) explains them in full.

| Role | Used by | Can do |
| --- | --- | --- |
| `bicycle_app` | The application backend (riders and staff act through it) | Call the operation functions and `submit_payment`. It has no table privileges, so every change goes through a function that checks the caller and writes the audit entry. |
| `bicycle_setup` | Administrators | Setup operations: `provision_staff`, `configure_tariffs`, `purge_expired_records`, `reset_baseline`, and the privileged data path used by seeds. |

Nobody has execute rights by default (`PUBLIC` is revoked), so each real login must be a member of one of these roles. Create them with your own passwords:

```powershell
$sql = @'
CREATE ROLE app_login   LOGIN PASSWORD '<app-password>'   IN ROLE bicycle_app;
CREATE ROLE setup_login LOGIN PASSWORD '<setup-password>' IN ROLE bicycle_setup;
'@
$sql | docker compose exec -T db sh -c 'psql --username=$POSTGRES_USER --dbname=$POSTGRES_DB --set=ON_ERROR_STOP=1'
```

Then connect from a database client with the same connection table as in step 6, using `app_login` or `setup_login` as the username. The logins are not part of the migrations on purpose: passwords do not belong in version control.

To try a role without creating a login, switch to it inside the `psql` session from step 6:

```sql
SET ROLE bicycle_app;
SELECT * FROM bicycle_rental.rental;                    -- ERROR: permission denied for table rental
SELECT bicycle_type, price_per_block FROM bicycle_rental.get_active_tariffs(1);   -- works (account 1 is Jan)
RESET ROLE;

SELECT has_function_privilege('bicycle_app',   'bicycle_rental.provision_staff(text,text,text,text)', 'EXECUTE') AS app_can_provision,
       has_function_privilege('bicycle_setup', 'bicycle_rental.provision_staff(text,text,text,text)', 'EXECUTE') AS setup_can_provision;
```

The last query returns `f | t`: only `bicycle_setup` can create staff accounts.

### 9. Run the demonstration queries

[db/seeds/demo_queries.sql](db/seeds/demo_queries.sql) walks through every major workflow as the application role, with commented expected output for each step:

```powershell
Get-Content -Raw db/seeds/demo_queries.sql | docker compose exec -T db sh -c 'psql --username=$POSTGRES_USER --dbname=$POSTGRES_DB --set=ON_ERROR_STOP=1'
```

| Section | Workflow | Main functions |
| --- | --- | --- |
| 1 | Sign-in and rider profile lookup | `authenticate_account`, `get_account`, `list_riders` |
| 2 | Station availability and active tariffs | `get_station_availability`, `get_active_tariffs` |
| 3 | Rental lifecycle | `check_rental_eligibility`, `start_rental`, `get_active_rental`, `return_rental`, `get_rental_history` |
| 4 | Simulated payment flow, including recovery of an uncertain payment | `request_payment`, `CALL submit_payment`, `get_rental_payment` |
| 5 | Staff operations | `block_rider`, `search_active_rentals`, `staff_return_rental`, `transfer_bicycle`, `get_bicycle_movement_history` |
| 6 | Fault and maintenance workflow | `submit_fault_report`, `open_maintenance_job`, `add_maintenance_task`, `complete_maintenance_job`, `handover_to_maintenance`, `return_from_maintenance` |
| 7 | Usage statistics and the audit log | `get_usage_statistics`, `get_station_pair_statistics`, `list_audit_entries_with_details` |
| 8 | Business-rule rejections | Each statement must fail with the stated error, for example a blocked rider starting a rental, or a `DELETE` on `audit_entry` or `rental` |

The script ends with `>> Done. All demonstration queries ran.` It can be run again; fleet positions and rider status are restored, while history (rentals, payments, audit entries) grows because it is append-only by design.


## Work on the project

### 1. Get the latest changes and create a branch

Start Docker Desktop. From the project folder, run the following with a clean Git working directory. Replace `<default-branch>` with the team's branch, usually `main` or `master`:

```powershell
git switch <default-branch>
git pull --ff-only
git switch -c feature/your-change
docker compose up -d --wait db
docker compose run --rm flyway migrate
```

Use a new branch name for each task. Pulling Git changes downloads migration files; running Flyway updates your local database.

### 2. Make your SQL change

Agree on the next available version with the team. Versions `001` through `030` already exist. Create a new SQL file in [db/migrations](db/migrations), for example `V031_short_description.sql` if that version has not been reserved.

Use **one underscore** between the version and description. Write project objects with the `bicycle_rental.` schema prefix. Preserve migrations already merged or shared; add a new migration to change their result. Changes made only in a database GUI will not reach your friends.

### 3. Apply and check your change

```powershell
docker compose run --rm flyway migrate
docker compose run --rm flyway validate
docker compose run --rm flyway info
```

Check the result in your database client. Fix errors before sharing the change.

### 4. Share it for review

```powershell
git diff
git status --short
git add <changed-file-path>
git commit -m "Describe your change"
git push -u origin feature/your-change
```

Repeat `git add` for each file you want to include. Never commit `.env` or private data.

Open a pull request on GitHub. Wait for the **Database setup** CI check to pass and ask a teammate to review before merging. CI starts a fresh database and checks the migrations automatically. See [the CI guide](docs/ci.md) for enabling it and [CONTRIBUTING.md](CONTRIBUTING.md) for team rules.

### 5. Stop when finished

```powershell
docker compose down
```

Your database data stays saved. Next time, start Docker Desktop and run `docker compose up -d --wait db` again.

## Documentation

- [Continuous integration and running the tests](docs/ci.md)
- [Access control and database roles](docs/access-control.md): `bicycle_app`, `bicycle_setup`, grants, retention purge
- [Bicycle movements](docs/bicycle-movements.md): station transfers, maintenance handover and return, history
- [Payments](docs/payments.md) and [audit integration](docs/audit-integration.md)
- [Database operations reference](docs/operations.md): every function and procedure, who may call it, and what it returns
- [Data dictionary](docs/data-dictionary.md)
- [Requirement checklist](docs/requirement-checklist.md)
- [Demonstration queries](db/seeds/demo_queries.sql) and the [demo seed](db/seeds/demo_seed.sql)
- [Entity-relationship diagram](docs/diagrams/Bike%20Rental%20v2%20ERD.mmd)
- Requirements: [docs/requirements](docs/requirements/Bicycle_Rental_V2.pdf)

## Troubleshooting and local reset

- **Docker command missing:** install Docker Desktop and reopen your terminal. If you use VS Code, fully close and reopen VS Code so its terminals inherit the updated PATH.
- **Cannot connect to Docker / HTTP 500 from `dockerDesktopLinuxEngine`:** run `docker info`. If it cannot show server details, resolve Docker Desktop/WSL startup before running Compose or Flyway. An open Docker Desktop window and a working `docker --version` are not sufficient.
- **WSL reports `HCS_E_SERVICE_NOT_AVAILABLE` or virtualization unavailable:** run `wsl --status`. For the WSL 2 backend, enable **Virtual Machine Platform** in Windows and hardware virtualization (Intel VT-x / AMD-V) in BIOS/UEFI. If firmware virtualization is already enabled, check the Windows feature and hypervisor startup settings. In **PowerShell as Administrator**, run:

  ```powershell
  wsl --install --no-distribution
  bcdedit /set hypervisorlaunchtype auto
  ```

  Restart Windows after saving your work, start Docker Desktop using Linux containers, and run `docker info` again. Once the server responds, repeat steps 4 and 5. This Windows prerequisite error occurs before PostgreSQL or migrations can run; changing database credentials or deleting the data volume will not fix it.
- **Port already in use:** change `POSTGRES_PORT` in `.env` to `5433`, run `docker compose up -d --wait db` again, and use `5433` in your database client.
- **Flyway reports `password authentication failed` after editing `.env`:** PostgreSQL keeps the password saved in its data volume. Editing `.env` or recreating the container does not update that saved login, and a healthy container does not verify password authentication. If you changed only the password, sync the existing login to the current settings without deleting data:

  ```powershell
  docker compose up -d --wait db
  $sql = @'
  \set ON_ERROR_STOP on
  \getenv local_password POSTGRES_PASSWORD
  SELECT format('ALTER ROLE %I PASSWORD %L', current_user, :'local_password') \gexec
  '@
  $sql | docker compose exec -T db sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB"'
  ```

  Run each command from the project folder. The here-string closing `'@` must start at the beginning of its line in PowerShell. This uses the official image's trusted local connection and reads the password inside the container, without printing it. If the `ALTER ROLE` command succeeds, repeat step 5. If you also changed `POSTGRES_USER` or `POSTGRES_DB`, restore their original values first.
- **Need logs:** run `docker compose logs --tail 100 db`.

To start over, **these commands permanently delete your local database data** and recreate it from the migrations. Back up anything you need first:

```powershell
docker compose down --volumes
docker compose up -d --wait db
docker compose run --rm flyway migrate
```

Repeat steps 7-9 afterwards to reload the demo data and re-run the demonstration queries.

See [simulated payment usage and recovery](docs/payments.md) for the payment procedure,
transaction boundaries, and retry behavior.

The [requirements specification](docs/requirements/Bicycle_Rental_V2.pdf) describes the planned project features.
