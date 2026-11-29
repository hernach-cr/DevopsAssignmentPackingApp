# PackWise

PackWise suggests a packing list for a trip from the destination's monthly climate and lets you tick items as you pack.
Assignment 2 splits the Assignment 1 monolith into two services, each with its own SQL Server database, packaged with
Docker and deployed to Azure by GitHub Actions.

**Live URL:** https://hchaconieu2024ui.z1.web.core.windows.net

| Part | What it does | Local port | Azure |
|---|---|---|---|
| `services/trips` | trips, destinations, climate data, packing-list recommendation | 5001 | Container App `hchacon-ieu2024-trips` |
| `services/packs` | packing items of each trip (suggested and custom) and their packed state | 5002 | Container App `hchacon-ieu2024-packs` |
| `ui/` | static HTML/JS pages that call both services | 5500 (nginx) | Storage static website `hchaconieu2024ui` |
| SQL Server | one database per service (`trips`, `packs`) | 1433 | Azure SQL server `hchacon-ieu2024-sqldk`, databases `hchacon-ieu2024-trips-db` and `hchacon-ieu2024-packs-db` |

The services only talk over HTTP (`PACKS_URL`, `TRIPS_URL`), with a 2-second timeout. If one is down, the other keeps
working (see ADR-6). Each service reads its connection string from `DATABASE_URL`.

```
ui ──▶ trips ──▶ SQL Server (trips)
  └──▶ packs ──▶ SQL Server (packs)
       trips ⇄ packs over HTTP
```

## Features

- 100 cities, picked by country and then city
- Packing list suggested from the destination's monthly temperature and rainfall
- Preview of the list before anything is saved
- Climate summary for the trip, for example "Hot temperature" and "Moderate rain"
- Saved trips that can be edited (destination, dates) or deleted; editing regenerates the suggested items and keeps custom items and ticks
- Checklist with packed status, quantities, custom items and a progress bar
- If packs is down, the trip page still loads and says the packing list is temporarily unavailable

## Repository layout

```
services/trips/     Flask app, migrations/, database/ (migration runner + CSV seed), tests/, Dockerfile, openapi.yaml
services/packs/     Flask app, migrations/, database/ (migration runner), tests/, Dockerfile, openapi.yaml
ui/                 static pages; config.js holds the services' URLs (overwritten by CD on Azure)
db/init.sql         creates the two local databases and one login per service
tests/integration/  tests across the seam, against the running services
.github/workflows/  ci.yml (every push and PR) and cd.yml (push to main)
system.yaml         description of the system, validated against system.schema.json
```

## Running locally with Docker Compose

Requirements: Docker Desktop.

1. Create `.env` from `.env.example` and choose three passwords:

   ```
   MSSQL_SA_PASSWORD=...
   TRIPS_DB_PASSWORD=...
   PACKS_DB_PASSWORD=...
   ```

   Rules: at least 8 characters with upper case, lower case and digits; only letters, digits, `-` and `_` (the
   passwords are placed inside `DATABASE_URL`); they must not contain `trips`, `packs` or `user`. `.env` is git-ignored.

2. Start everything:

   ```
   docker compose up --build
   ```

   Order: `sqlserver` becomes healthy → `db-init` creates the databases and logins (retries while SQL Server starts)
   and exits → `trips` and `packs` apply their migrations (trips also loads the climate CSV) and start → `ui`.

3. Open http://localhost:5500.

`docker compose down` stops everything and keeps the data; `docker compose down -v` also deletes it.
Changing a password in `.env` does not change a login that already exists; reset with
`docker compose rm -sf sqlserver` and start again.

## Running a single service

Start only SQL Server and the database job, then run the service with Python 3.12+:

```
docker compose up -d sqlserver db-init
cd services/packs
pip install -r requirements.txt
# PowerShell:
$env:DATABASE_URL = "mssql://packs_user:<PACKS_DB_PASSWORD>@localhost:1433/packs"
python app.py
```

For trips use `trips_user`, the trips password and the `trips` database. The other service's URL defaults to
`http://localhost:5001` / `http://localhost:5002`, and the UI origin to `http://localhost:5500`
(see `system.yaml` for every variable). `GET /health` returns 200 with `db` and `version`, or 503 if the database
is unreachable.

## Running the tests and coverage

**Unit tests** (one service at a time, the other service is faked). They need SQL Server running and create their own
test databases (`trips_test`, `packs_test`), so they never touch the app's data:

```
docker compose up -d sqlserver
# PowerShell:
$env:MSSQL_SA_PASSWORD = "<the value in .env>"
cd services/trips
pytest --cov=trips --cov=database --cov=app --cov-report=term
cd ../packs
pytest --cov=packs --cov=database --cov=app --cov-report=term
```

**Integration tests** (the real services over HTTP, across the seam):

```
docker compose up -d --build
pip install -r tests/integration/requirements.txt
pytest tests/integration -v
```

**Lint:** `flake8 --max-line-length 120 .` inside each service folder.

## API

**trips** (`services/trips/openapi.yaml`)

| Method and path | Purpose |
|---|---|
| `GET /health` | 200 with `db` and `version`, or 503 if the database is unreachable |
| `GET /api/countries`, `GET /api/cities?country=` | Values for the destination dropdowns |
| `POST /trips/preview` | Suggested list and climate summary, nothing saved |
| `GET /trips` | List of trips |
| `POST /trips` | Create a trip and send its suggested list to packs (`packing_list_saved` says if packs answered) |
| `GET /trips/<id>` | A trip and its climate (items come from packs) |
| `PUT /trips/<id>` | Edit destination or dates and send the regenerated list to packs |
| `DELETE /trips/<id>` | Delete a trip and ask packs to delete its items |

**packs** (`services/packs/openapi.yaml`)

| Method and path | Purpose |
|---|---|
| `GET /health` | 200 with `db` and `version`, or 503 |
| `GET /trips/<id>/items` | Items of a trip (with `added_at`) |
| `POST /trips/<id>/items` | Add a custom item (packs checks with trips that the trip exists) |
| `PUT /trips/<id>/items/recommended` | Replace the suggested items, keeping custom items and ticks (called by trips) |
| `DELETE /trips/<id>/items` | Delete all items of a trip (called by trips) |
| `PATCH /items/<id>` | Change `packed` and/or `quantity` |
| `DELETE /items/<id>` | Remove an item |

UI pages: `index.html` (home), `new.html` (plan a trip), `trips.html` (saved trips), `trip.html?id=<id>` (climate and checklist).

## How the recommendation works

1. The month used is the one with the most days in the trip (a tie goes to the earlier month).
2. The month's average temperature picks a band: freezing below 0 °C, cold below 10, cool below 17, mild up to 25, hot above 25.
3. Each band has a list of items with a rate per day and a minimum. Quantity is rate × days, rounded up, never below the minimum. Trips longer than 8 days are packed for 8 days, assuming laundry is available.
4. Rainfall above 100 mm in the month adds a raincoat and an umbrella. If a city has no rainfall data, no rain gear is added.
5. Beach items are added for coastal cities when the month is warmer than 20 °C and has at most 200 mm of rain.

## Data

- **Temperature:** Berkeley Earth, "Climate Change: Earth Surface Temperature Data" (Kaggle). Monthly averages for Jan 2003 to Aug 2013, for 100 cities.
- **Rainfall:** Wikipedia, "List of cities by average precipitation". Available for 73 of the 100 cities; the other 27 are stored as empty values instead of guesses.

The trips service loads `services/trips/data/climate_monthly.csv` into its database at start-up, once.

## How deployment works

- **CI** (`.github/workflows/ci.yml`) runs on every push (except `main`) and every pull request: validates
  `system.yaml` against `system.schema.json` and both OpenAPI documents, lints and unit-tests each service with
  coverage ≥ 70 % against a SQL Server container, builds every image and runs the integration tests on the compose
  stack. It uses random throw-away passwords and never touches Azure.
- **CD** (`.github/workflows/cd.yml`) runs on push to `main` (only through merged pull requests). It calls CI, then:
  builds both images and pushes them to GHCR tagged with the commit SHA
  (`ghcr.io/hernach-cr/packwise-trips:<sha>`, `packwise-packs:<sha>`); signs in to Azure with OIDC as a managed
  identity (no stored password); stores each `DATABASE_URL` as a Container Apps secret and points each app at its new
  image (also setting `GIT_SHA`); writes `ui/config.js` with the services' URLs and uploads `ui/` to the static website;
  and waits until both `/health` endpoints return 200 (up to about 6 minutes, for cold starts).
- Migrations run at service start-up (one replica only), each file exactly once, recorded in `schema_migrations`.

## Reproducing the initial Azure setup

Run once in Azure Cloud Shell (Bash), in an Azure for Students subscription. Passwords are typed with `read -s` and
never written anywhere.

```bash
PREFIX=hchacon-ieu2024
RG=rg-$PREFIX
LOC=germanywestcentral
SQL_LOC=denmarkeast
STORAGE=hchaconieu2024ui
ENV=$PREFIX-env
SQL=$PREFIX-sqldk
GH_REPO=hernach-cr/DevopsAssignmentPackingApp
az account set --subscription "Azure for Students"
az policy assignment list --query "[].parameters.listOfAllowedLocations.value" -o tsv   # allowed regions

# Providers and resource group
for p in Microsoft.App Microsoft.OperationalInsights Microsoft.Sql Microsoft.Storage Microsoft.ManagedIdentity; do
  az provider register --namespace $p
done
az group create --name $RG --location $LOC

# UI: storage static website
az storage account create --name $STORAGE --resource-group $RG --location $LOC --sku Standard_LRS --kind StorageV2
az storage blob service-properties update --account-name $STORAGE --static-website --index-document index.html
UI_ORIGIN=https://hchaconieu2024ui.z1.web.core.windows.net

# SQL server and two serverless databases
read -s -p "SQL admin password: " SQL_ADMIN_PWD; echo
az sql server create --name $SQL --resource-group $RG --location $SQL_LOC --admin-user sqladmin --admin-password "$SQL_ADMIN_PWD"
az sql server firewall-rule create --resource-group $RG --server $SQL --name AllowAzureServices --start-ip-address 0.0.0.0 --end-ip-address 0.0.0.0
for svc in trips packs; do
  az sql db create --resource-group $RG --server $SQL --name $PREFIX-$svc-db \
    --edition GeneralPurpose --compute-model Serverless --family Gen5 \
    --min-capacity 0.5 --capacity 1 --auto-pause-delay 60 --max-size 2GB \
    --backup-storage-redundancy Local
done

# One contained user per database (temporary firewall rule for Cloud Shell's IP)
read -s -p "trips_user password: " TRIPS_PWD; echo
read -s -p "packs_user password: " PACKS_PWD; echo
curl -sSL https://github.com/microsoft/go-sqlcmd/releases/latest/download/sqlcmd-linux-amd64.tar.bz2 | tar -xj -C ~
MYIP=$(curl -s https://api.ipify.org)
az sql server firewall-rule create --resource-group $RG --server $SQL --name setup-ip --start-ip-address $MYIP --end-ip-address $MYIP
~/sqlcmd -S $SQL.database.windows.net -d $PREFIX-trips-db -U sqladmin -P "$SQL_ADMIN_PWD" -Q "CREATE USER trips_user WITH PASSWORD = '$TRIPS_PWD'; ALTER ROLE db_ddladmin ADD MEMBER trips_user; ALTER ROLE db_datareader ADD MEMBER trips_user; ALTER ROLE db_datawriter ADD MEMBER trips_user;"
~/sqlcmd -S $SQL.database.windows.net -d $PREFIX-packs-db -U sqladmin -P "$SQL_ADMIN_PWD" -Q "CREATE USER packs_user WITH PASSWORD = '$PACKS_PWD'; ALTER ROLE db_ddladmin ADD MEMBER packs_user; ALTER ROLE db_datareader ADD MEMBER packs_user; ALTER ROLE db_datawriter ADD MEMBER packs_user;"
az sql server firewall-rule delete --resource-group $RG --server $SQL --name setup-ip

# Container Apps (placeholder image; the first deploy replaces it)
az containerapp env create --name $ENV --resource-group $RG --location $LOC
for svc in trips packs; do
  PORT=$([ $svc = trips ] && echo 5001 || echo 5002)
  az containerapp create --name $PREFIX-$svc --resource-group $RG --environment $ENV \
    --image mcr.microsoft.com/k8se/quickstart:latest --target-port $PORT --ingress external \
    --min-replicas 0 --max-replicas 1 --cpu 0.25 --memory 0.5Gi
done
TRIPS_URL=https://$(az containerapp show -n $PREFIX-trips -g $RG --query properties.configuration.ingress.fqdn -o tsv)
PACKS_URL=https://$(az containerapp show -n $PREFIX-packs -g $RG --query properties.configuration.ingress.fqdn -o tsv)
az containerapp secret set -n $PREFIX-trips -g $RG --secrets database-url="mssql://trips_user:$TRIPS_PWD@$SQL.database.windows.net:1433/$PREFIX-trips-db"
az containerapp update -n $PREFIX-trips -g $RG --set-env-vars DATABASE_URL=secretref:database-url PACKS_URL=$PACKS_URL UI_ORIGIN=$UI_ORIGIN
az containerapp secret set -n $PREFIX-packs -g $RG --secrets database-url="mssql://packs_user:$PACKS_PWD@$SQL.database.windows.net:1433/$PREFIX-packs-db"
az containerapp update -n $PREFIX-packs -g $RG --set-env-vars DATABASE_URL=secretref:database-url TRIPS_URL=$TRIPS_URL UI_ORIGIN=$UI_ORIGIN

# Identity for the pipeline (OIDC), Contributor on the resource group only
az identity create --name $PREFIX-github --resource-group $RG --location $LOC
PRINCIPAL_ID=$(az identity show -n $PREFIX-github -g $RG --query principalId -o tsv)
RG_ID=$(az group show -n $RG --query id -o tsv)
az role assignment create --assignee-object-id $PRINCIPAL_ID --assignee-principal-type ServicePrincipal --role Contributor --scope $RG_ID
az identity federated-credential create --name github-main --identity-name $PREFIX-github --resource-group $RG \
  --issuer https://token.actions.githubusercontent.com --subject "repo:${GH_REPO}:ref:refs/heads/main" --audiences api://AzureADTokenExchange
az identity federated-credential create --name github-main-ids --identity-name $PREFIX-github --resource-group $RG \
  --issuer https://token.actions.githubusercontent.com --subject "repo:hernach-cr@230122146/DevopsAssignmentPackingApp@1387967979:ref:refs/heads/main" --audiences api://AzureADTokenExchange

# Read access for the professors
for p in amartini@faculty.ie.edu bserra@faculty.ie.edu; do
  az role assignment create --assignee $p --role Reader --scope $RG_ID
done
```

Then, in GitHub → Settings → Secrets and variables → Actions:

- **Secrets:** `AZURE_CLIENT_ID` (the identity's client ID), `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`,
  `TRIPS_DB_PASSWORD`, `PACKS_DB_PASSWORD`.
- **Variables:** `PREFIX`, `RESOURCE_GROUP`, `UI_STORAGE`, `SQL_SERVER`, `TRIPS_URL`, `PACKS_URL`.

After the first deploy, make both GHCR packages (`packwise-trips`, `packwise-packs`) public so Azure can pull them.

### Differences from the deployment guide, and why

| Guide | This deployment | Reason |
|---|---|---|
| Free-offer serverless databases | Serverless without the free offer, 0.5–1 vCore, 2 GB, auto-pause 60 min, paid from student credit | germanywestcentral, switzerlandnorth and italynorth refused new SQL servers; denmarkeast and spaincentral did not offer the free database. Auto-pause 15 min was rejected for this size. |
| SQL server `<prefix>-sql` | `hchacon-ieu2024-sqldk` in denmarkeast | The failed attempt kept `<prefix>-sql` reserved in germanywestcentral. |
| `sqlcmd` in Cloud Shell | go-sqlcmd downloaded from Microsoft's GitHub releases | It was not installed in Cloud Shell. |
| One federated credential | Two (name and numeric-ID subjects) | GitHub sent the subject with numeric IDs, as the guide warns. |

## Secrets

No secret is stored in the repository. Locally they live in `.env` (git-ignored); in CI they are random per run; on
Azure they are GitHub Actions secrets passed to Container Apps as secrets. **Leaked-secret incidents: none.**

## Known limitations

- No user accounts; all trips are shared.
- `accommodation_type` is saved with a trip but does not change the recommendation.
- Climate figures are monthly averages from 2003 to 2013, not forecasts.
- A trip that spans two months uses the climate of the month with more days.
- On Azure, the first request after a quiet period can take about a minute (container start plus database resume). A trip created during that time may be saved without its list; editing the trip regenerates it (ADR-8).
- Calls between the services are not retried; a trip deleted while packs is down can leave orphaned items (ADR-6, ADR-10).

## Documentation

- `ADR.md`: design decisions (ADR-6 split, ADR-7 data and migrations, ADR-8 Azure hosting, ADR-9 CI and testing,
  ADR-10 what was not built).
- `AI_USAGE.md`: how AI was used, including infrastructure files.
- `system.yaml`, `services/*/openapi.yaml`: system and API description.
