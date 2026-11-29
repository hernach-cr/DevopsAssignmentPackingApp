# Assignment 1
## 1. Backend language and framework
Date: 28/09
Status: Decided
Context: I needed to pick a backend framework for a small app, and I wanted something easy to work with rather than something more complex.
Decision: I used Flask as my backend framework, mainly because it's the one I know best and I found it the simplest and easiest to work with for an app like this.
Alternatives considered: I considered FastAPI because it looked interesting for its automatic input validation, but I don't have much experience with it, so I decided against it.
Consequences: I write every SQL query by hand instead of using an ORM, and I validate things like trip dates myself, which is more work, but I understand every part of the data much better.

## 2. How I decided for the two domains to be independent
Date: 03/10
Status: Decided
Context: I wanted better organization that visually separates the different activities the app performs, and makes it instantly clear to someone reading the repo where each domain's code lives.
Decision: The packing domain's routes never call the recommendation logic directly. They only read and write rows in packing_items using trip_id as the only connection point. When a trip is created, the trips domain calls the recommendation function once and inserts the results into packing_items. After that, the packing domain treats recommended and user-added items the same way, with no knowledge of how they were generated.
Alternatives considered: I thought about having the packing domain suggest quantities for new custom items based on the trip's days or climate, but I decided against it because I preferred letting the user decide the quantity themselves.
Consequences: This separation has held up well in practice as one domain only ever uses a  suggestion from the other at  time of the creation of the trip, and everything else stays fully independent. This also means the packing domain could become its own microservice later with no changes needed, since it never reaches into the trips domain's logic.

## 3. Data schema decision in SQLite
Date: 25/09
Status: Superseded by [7]
Context: I needed a schema that keeps my two feature domains separate from each other. One domain looks for information inside the climate dataset and suggests while the other domain takes that suggestion and lets the user add or delete items from it.
Decision: The first table contains the cities, and next to it the average precipitation and temperature for each month in 11 years. The trips table stores where and when a trip takes place, which is used to generate the clothing suggestion. The packing_items table uses the suggested data from a trip and lets the user add or erase items using that suggestion.
Alternatives considered: Another option would have been linking climate data to clothing types through a new dataset for the clothes. Instead, I chose to code that linking through Python, calculating quantities based on the weather and the number of days the user stays. I chose this because it gives less complexity when changing decisions about temperature, rain, or clothing rules later.
Consequences: This design makes it easier to change variables and rules later. However, some values aren't linked to real data and come back as null, in which case I skip the value instead of guessing it.

## 4. Testing approach
Date: 30/09
Status: Superseded by [9]
Context: The assignment requires at least 70% coverage of the core business logic, so I had to decide where to spend the tests. Dates and clothing recommendation are where wrong answers would most likely appear, and recommending clothes for a specific trip is the core of the app.
Decision: I focused my tests on the thresholds and quantities, with assertions checking that a given temperature, rainfall amount or trip length returns the expected band, item or quantity. I also tested the month selection for trips and added route tests for the main success and error responses.
Alternatives considered: I could have tested the HTML page routes as well, but I judged them less important because any mistake there can be seen directly in the frontend and wouldn't break the core recommendation logic.
Consequences: Coverage is 83% overall. The recommendation.py  and dates.py files are at 94 and 100%  and packs/routes.py is at 96%, but trips/routes.py is the thinnest at 71%. Its untested lines are the routes I only checked by hand in the browser, such as the page and dropdown routes and the delete-trip route, plus a few error branches, and none of the frontend JavaScript is covered by automated tests. In exchange, when I change a clothing rule or a threshold, the tests show right away whether any recommendation changed.

## 5. Laundry assumption based on trip length 
Date: 28/09
Status: Decided
Context: The recommendation needs to know how many days of clothes to pack. Longer trips could assume laundry access, but that really depends on accommodation type (apartment vs hostel), not just trip length.
Decision: I assume laundry is available for any trip over 8 days, based on length alone. accommodation_type is stored in the  tripstable but not used by the recommendation algorithm.
Alternatives considered: I considered branching the laundry cap by accommodation type as for example, apartments getting a 8-day cap and hostels a longer one, since they're less likely to have a washing machine. I rejected this for v1 to keep the core algorithm and its tests simpler, at the cost of some accuracy for hostel or camping trips.
Consequences: A 12-day hostel trip is packed as if laundry exists at day 8, which may under-pack for travelers without real laundry access. 

# Assignment 2 
## 6. Splitting PackWise into two services
Date: 17/11
Status: Decided
Context: Assignment 2 requires one service per domain, each with its own database. In Assignment 1 both domains lived in one Flask app and shared one SQLite file.
Decision:+ The trips service owns trips, locations and climate_monthly, and the packs service owns packing_items, where trip_id is now a plain number with no foreign key. The only things that cross the seam are HTTP calls. Packs asks trips whether a trip exists before adding an item. If the other service does not answer, each service keeps working. The UI calls both services directly, so trips no longer returns items.
Alternatives considered: Refusing to create or delete a trip when packs is down would keep the data consistent, but it would make trips depend on packs, which is what I wanted to avoid. 
Consequences: Because there is no foreign key across the seam, a trip deleted while packs is down leaves orphaned items in packs. They are invisible to the user, and a cleanup job could remove them later. A trip created while packs is down has no packing list, and the response says that the packing list is false, but the user can regenerate the list by editing the trip once packs is back.


## 7. Moving from one SQLite file to one SQL Server database per service
Date: 24/11
Status: Decided
Context: Assignment 2 requires one database per service on SQL Server, and a schema that can change over time without losing the data already stored.
Decision: Locally, one SQL Server container holds two databases, trips and packs with one login per service. Each login can only open its own database, so trips cannot read packs's tables and the other way round. The script checks whether each database and login exists before creating it, so it is safe to run on every docker compose up. The schema is built by numbered SQL files in each service's migrations folder. A small runner applies them at start-up in number order and stores the name of each applied file in a migrations table. A migration and its record are committed together, so a failed migration is never marked as applied. 
Alternatives considered: Keeping schema.sql with CREATE TABLE IF NOT EXISTS, but that only works for new tables and cannot change a table that already has data. Using Alembic, which is more powerful but adds a tool I would have to learn and explain for only a few migrations.
Consequences: Integrity lost at the seam: the id of packing items has no foreign key to trips any more, and ON DELETE CASCADE is gone, because the two tables live in different databases. This is compensated in code, if packs is down at that moment, orphaned items can remain.  Recovery plan for a bad migration: A migration that has run anywhere shared is never edited or renamed so a mistake is fixed with a new numbered migration. If a bad migration reaches Azure, I redeploy the previous image and then ship a fix migration. Before a risky migration I can export the database with an Azure SQL backup, which serverless databases keep automatically.

## 8. Serverless hosting on Azure
Date: 29/11
Status: Decided
Context: The system has to run on Azure in my own Azure for Students subscription.
Decision: The two services run as Azure Container Apps in germanywestcentral. The UI is a Storage static website . Each service has its own serverless Azure SQL database on one logical server, hchacon-ieu2024-sqldk in denmarkeast, and connects with its own contained user that can only reach its own database. Logs go to the Log Analytics workspace created with the environment. The pipeline signs in with a user-assigned managed identity through OIDC, so no Azure password is stored anywhere.
Alternatives considered: The guide's free SQL offer. I could not use it: germanywestcentral, switzerlandnorth and italynorth refused new SQL servers, and denmarkeast and spaincentral did not offer the free database. A 15-minute auto-pause was rejected by Azure for this size, so it is 60 minutes. Keeping one replica always running would remove cold starts, but it would cost money all the time.
Consequences: containers cost nothing while scaled to zero and the databases only cost storage while paused, with real use the student credit lasts.  after a night idle the first request took some time, because the container starts and the database resumes so the connection code retries 10 times every 3 seconds while the database wakes up . The first CD health check failed because packs answered after the 30-second curl limit, so I raised it to 90 seconds. Because trips gives packs only 2 seconds, the first trip created after idle can be saved without its list. Migrations run at start-up, which is safe because there is only one replica, so two containers never run the same migration at once. At 100x traffic I would raise max replicas and use a migration step in the pipeline instead of at start-up , keep a minimum of 1 replica for the services, move the databases to provisioned compute or a higher vCore range, put both in the same region to cut latency, and run the services with a production server like gunicorn instead of Flask's development server.


## 9. CI pipeline and testing strategy
Date: 26/11
Status: Decided
Context: Now there are two services, two databases, Docker images and automatic deployment from main, so a mistake that reaches main would go straight to Azure. I needed checks that run on every push and pull request, on a clean machine, before anything is merged.
Decision: One GitHub Actions workflow  uns four jobs in parallel on every push and pull request. validate checks system.yaml against the system.schema.json and both openapi.yaml files against the OpenAPI specification. test runs once per service, it starts only the SQL Server container from docker-compose.yml, lints the code with flake8, and runs the unit tests with pytest, failing if coverage is below 70%. integration builds every Docker image with docker compose up --build, waits until both health endpoints return 200, and runs the cross-seam tests in integration. CI creates random throw-away passwords on every run, so it needs no secrets and never touches Azure SQL.
Alternatives considered: Running the integration tests with a stub of the other service instead of the real one. It is faster, but it would only test my guess of how the other service behaves, not the real contract. 
Consequences: CI saw that after the switch to SQL Server, IDs came back as Decimal and were sent as text in the JSON. The first CI run failed on lint and the second passed after the fixes.

## 10. What I deliberately did not build: reliable retries between the services
Date: 29/11
Status: Decided
Context: The services call each other over HTTP with a 2 second timeout, and if the other service does not answer, the call is simply given up. after idle, packs takes almost a minute to wake up, so the first trip created can be saved without its packing list, and a trip deleted while packs is down leaves orphaned items.
Decision: I did not build a message queue or an "outbox" (saving each failed call in the database and retrying it in the background until it succeeds). Instead the response says packing_list_saved: false, the user can regenerate the list by editing the trip, and orphaned items are harmless because no trip points to them.
Alternatives considered: A message broker such as Azure Service Bus, or an outbox table in trips with a background worker that retries failed calls to packs. Both would make the two services eventually consistent without the user doing anything.
The system stays simple, has no extra Azure resource with a fixed cost, and fits the brief's limits. The price is that the user sometimes has to regenerate a list, and orphaned items can pile up. It would be worth building when there are many users or when orphaned rows start to cost storage.