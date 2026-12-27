# Open Finance API (Serverless)

A serverless Open Finance API on AWS, provisioned entirely with Terraform. Applications request a user's **consent** to access financial data, and a second workflow **aggregates** accounts and balances across several institutions in parallel, tolerating partial failures.

The project focuses on orchestration with **AWS Step Functions**, least-privilege IAM, and infrastructure as code.

## Highlights

- Two Step Functions workflows with different execution models: **Standard** for the consent lifecycle, **Express (synchronous)** for aggregation.
- API Gateway calls Step Functions **directly**, without a Lambda in between.
- `Map` state fans out to every institution; `Retry` with exponential backoff and jitter handles transient errors; `Catch` turns a failed institution into a partial result.
- Compensation path: if risk evaluation fails, the consent is marked `ERROR` instead of staying `PENDING`.
- OAuth2 `client_credentials` with Cognito, scope-based authorization per route.
- Direct DynamoDB integrations from Step Functions (no Lambda for simple reads and updates).
- One IAM role per function, scoped to the exact resources it touches.
- Remote Terraform state in S3 with native locking.

## Architecture

```mermaid
flowchart LR
    Client([Client application])
    Cognito[Amazon Cognito<br/>OAuth2 client_credentials]
    APIGW[API Gateway<br/>HTTP API + JWT authorizer]
    ConsentSM[[Step Functions Standard<br/>consent-flow]]
    AggSM[[Step Functions Express<br/>aggregation-flow]]
    GetL[Lambda<br/>get-consent]
    CreateL[Lambda<br/>create-consent]
    RiskL[Lambda<br/>evaluate-risk]
    FetchL[Lambda<br/>fetch-institution-data]
    DDB[(DynamoDB<br/>consents)]

    Client -- 1. client credentials --> Cognito
    Client -- 2. Bearer token --> APIGW
    APIGW -- POST /consents --> ConsentSM
    APIGW -- POST /aggregations --> AggSM
    APIGW -- GET /consents/id --> GetL
    ConsentSM --> CreateL
    ConsentSM --> RiskL
    ConsentSM -- UpdateItem --> DDB
    CreateL --> DDB
    GetL --> DDB
    AggSM -- Query by user --> DDB
    AggSM -- Map, parallel --> FetchL
```

| Route | Scope | Target |
| --- | --- | --- |
| `POST /consents` | `open-finance/consents.write` | Starts the `consent-flow` execution (async, `202 Accepted`) |
| `GET /consents/{consent_id}` | `open-finance/consents.read` | Lambda reads the consent from DynamoDB |
| `POST /aggregations` | `open-finance/aggregations.read` | Runs the `aggregation-flow` synchronously |

## Workflows

### Consent flow (Standard)

```mermaid
flowchart TD
    A([Start]) --> B[CreateConsent<br/>Lambda, status PENDING]
    B -- ValidationError --> X1([Fail: InvalidConsentRequest])
    B -- other error --> X2([Fail: ConsentCreationFailed])
    B --> C[EvaluateRisk<br/>Lambda]
    C -- error after retries --> D[MarkConsentError<br/>DynamoDB UpdateItem]
    D --> X3([Fail: RiskEvaluationFailed])
    C --> E{DecideOutcome}
    E -- APPROVED --> F[ApproveConsent<br/>DynamoDB UpdateItem]
    E -- otherwise --> G[RejectConsent<br/>DynamoDB UpdateItem]
    F --> H([End])
    G --> H
```

The execution name is the API request ID and is passed to the Lambda as the `consent_id`. The client learns the identifier from the `executionArn` in the `202` response. The server decides the identifier, so a client cannot choose its own.

Risk rules are simulated: a base score, plus points per permission, for transaction access, unsupported institutions and blocked users. A score below 60 is approved.

### Aggregation flow (Express, synchronous)

```mermaid
flowchart TD
    A([Start]) --> V{ValidateInput}
    V -- no user_id --> X([Fail: InvalidAggregationRequest])
    V --> Q[GetApprovedConsents<br/>DynamoDB Query on GSI<br/>status APPROVED, not expired]
    Q --> H{HasConsents}
    H -- none --> N([NO_CONSENT])
    H -- some --> M

    subgraph M [Map: one branch per institution, MaxConcurrency 5]
        direction TB
        F[FetchInstitutionData<br/>Lambda + Retry with backoff] -- success --> OK([status OK])
        F -- Catch after retries --> UN([status UNAVAILABLE])
    end

    M --> C[Consolidate<br/>JSONata: total balance + overall status]
    C --> R([COMPLETE, PARTIAL or UNAVAILABLE])
```

The data returned per institution is limited by the consent permissions: accounts need `ACCOUNTS_READ`, balances need `BALANCES_READ`, transactions need `TRANSACTIONS_READ`. In this simulation `bank_c` is always unavailable, to demonstrate partial results.

## Repository layout

```
bootstrap/   Terraform for the remote state bucket (applied once, local state)
infra/       Terraform root module: API, workflows, Lambdas, DynamoDB, Cognito
src/         Lambda source code (Python 3.12)
tests/       Unit tests
docs/        Additional documentation
```

## Technology

| Area | Choice |
| --- | --- |
| Orchestration | AWS Step Functions (Standard and Express), JSONata |
| Compute | AWS Lambda, Python 3.12, arm64 |
| API | Amazon API Gateway HTTP API, JWT authorizer |
| Auth | Amazon Cognito, OAuth2 `client_credentials`, resource server scopes |
| Data | Amazon DynamoDB, on-demand, point-in-time recovery, TTL, GSI by user |
| Observability | CloudWatch Logs (14-day retention), X-Ray tracing, API access logs |
| IaC | Terraform >= 1.10, AWS provider 6.x, S3 backend with lockfile |

## Getting started

Prerequisites: Terraform >= 1.10, AWS CLI v2, Python 3.12, AWS credentials with permission to create the resources above. The default region is `us-east-1`.

```bash
# 1. Create the remote state bucket (once)
cd bootstrap
terraform init
terraform apply

# 2. Deploy the application
cd ../infra
cp backend.hcl.example backend.hcl      # set the bucket name from step 1
terraform init -backend-config=backend.hcl
terraform plan
terraform apply
```

Remove everything with `terraform destroy` in `infra/`. The state bucket in `bootstrap/` has `prevent_destroy` and must be removed manually.

## Usage

```bash
cd infra
API=$(terraform output -raw api_url)
TOKEN_URL=$(terraform output -raw cognito_token_endpoint)
CLIENT_ID=$(terraform output -raw cognito_client_id)
CLIENT_SECRET=$(aws cognito-idp describe-user-pool-client \
  --user-pool-id "$(terraform output -raw cognito_user_pool_id)" \
  --client-id "$CLIENT_ID" --query UserPoolClient.ClientSecret --output text)

# Obtain an access token
TOKEN=$(curl -s -X POST "$TOKEN_URL" -u "$CLIENT_ID:$CLIENT_SECRET" \
  -d 'grant_type=client_credentials&scope=open-finance/consents.read open-finance/consents.write open-finance/aggregations.read' \
  | python3 -c 'import sys,json; print(json.load(sys.stdin)["access_token"])')

# Request a consent (returns 202 with an executionArn; its last segment is the consent id)
curl -s -X POST "$API/consents" -H "Authorization: Bearer $TOKEN" \
  -H 'content-type: application/json' \
  -d '{"user_id":"u2","institution_id":"bank_a","permissions":["ACCOUNTS_READ","BALANCES_READ"]}'

# Read it back
curl -s "$API/consents/<consent_id>" -H "Authorization: Bearer $TOKEN"

# Aggregate across institutions
curl -s -X POST "$API/aggregations" -H "Authorization: Bearer $TOKEN" \
  -H 'content-type: application/json' -d '{"user_id":"u2"}'
```

Supported simulated institutions: `bank_a`, `bank_b`, `bank_c` (always unavailable). A user whose ID starts with `blocked_` is always rejected.

The aggregation response is the raw Step Functions `StartSyncExecution` result, so the consolidated data is a JSON string in the `output` field.

## Design decisions

- **Standard for consents, Express for aggregation.** Consent creation writes data and may grow into long-running steps such as manual review, so it needs exactly-once execution and full history. Aggregation is short and read-only, so it can be Express and synchronous.
- **API Gateway to Step Functions without Lambda.** Fewer moving parts and lower latency. The cost is that the response is not reshaped, which HTTP API cannot do.
- **Service integrations over Lambda where possible.** Status updates and the per-user consent query used by aggregation are DynamoDB calls made directly from the state machine. Lambda is used only for validation, risk rules and institution access.
- **Partial results by design.** One failing institution should not fail the whole aggregation, so each Map branch catches its own errors.
- **Explicit IAM per function.** Each Lambda and workflow has its own role with only the actions and resources it uses. Log groups are created by Terraform with a fixed retention instead of relying on default permissions.

## Known limitations

- The client sends `user_id` in the request body. Any authenticated application can read any user's data. A production system would bind consents to the end user through an authorization code flow with user login.
- Institutions and risk rules are simulated.
- Balances in different currencies would be summed without conversion. All simulated data is in COP.
- The aggregation query does not paginate and reads at most 1 MB of consents. Two approved consents for the same institution trigger two fetches.
- API throttling is fixed at 5 requests per second with a burst of 10.

## Roadmap

- [x] Terraform foundation and remote state
- [x] Consent flow (Standard workflow)
- [x] OAuth2 authentication with scope-based authorization
- [x] Multi-institution aggregation (Express workflow, Map, partial failures)
- [ ] CI/CD with GitHub Actions and OIDC
- [ ] Unit tests for the Lambda functions
- [ ] Consent events with EventBridge, SNS and an SQS dead-letter queue
