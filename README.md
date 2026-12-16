# Guidance for Advertising Agents

> ## `main` is now v4: security hardening, AdCP cleanup, and demo UI additions
>
> v4 builds on v3 (release notes below). The previous version is preserved on the [**`v3`**](https://github.com/aws-solutions-library-samples/guidance-for-advertising-agents-on-aws/tree/v3) branch. If you have a working v3 deployment and are not ready to move, stay on `v3`. Review [Breaking changes from v3](#breaking-changes-from-v3) before upgrading. The v2 version remains on the [`v2`](https://github.com/aws-solutions-library-samples/guidance-for-advertising-agents-on-aws/tree/v2) branch.
>
> ### What v4 adds
>
> - **AdCP agents can be removed cleanly.** `./scripts/deploy-ecosystem.sh --cleanup` now removes the Phase 9 AdCP reference agents as its first step, and the new `--cleanup-adcp` flag removes only those agents while leaving the rest of the stack running. Both call the new `scripts/cleanup_adcp_agents.py`, which derives the AdCP instance prefix, prints an inventory, asks once to confirm, and asks separately before scheduling the KMS signing key for deletion. In v3, `--cleanup` left the AdCP resources behind and they kept billing. See [Cleanup](#cleanup).
> - **Chat export as Markdown.** The chat toolbar has new buttons to copy the visible conversation to the clipboard or download it as a `.md` file, alongside the existing PDF export.
> - **Demo universe glossary.** A slide-over glossary panel in each chat tab explains the fictional Meridian Media Group publisher brands used in the demo data. The content lives in `bedrock-adtech-demo/src/assets/glossary.json`.
> - **Security scan findings resolved.** CodeQL, bandit, cfn_nag, semgrep, gitleaks, and Dependabot findings were fixed or justified. The changes that affect you are listed under the behavior changes below.
> - **AdCP reference buyer conformance fixes.** `adcp_sync_accounts` now sends the `billing` party that AdCP 3.1 requires on every entry, so sellers that validate against the schema no longer reject it with `INVALID_REQUEST`. Set it with the optional `billing` argument or `BUYER_ACCOUNT_BILLING` (`operator`, `agent`, or `advertiser`; default `operator`). A seller registry entry can also set `"a2a_version": "1.0"` to reach a seller that serves only A2A 1.0. The default stays `0.3`, so existing entries are unchanged. When no governance agent is configured, the media buy refusal now says that booking needs one and points to the reference governance agent. See [`external-agents/adcp/agents/buyer/reference-buyer/README.md`](external-agents/adcp/agents/buyer/reference-buyer/README.md).
> - **Patched dependencies.** PyJWT 2.15.1, mcp 1.30.0, pillow 13.0.0, python-dotenv 1.2.2, and refreshed lockfiles across the AdCP agents and the buyer agent. The buyer UI moves to dompurify 3.4.17, vite 8.2.4, and vitest 4.1.12.
> - **One Campaign Agent for AdCP media buying.** The seven "Agentic Advertising Ecosystem" agents are replaced by a single `CampaignAgent` (*Campaign Agent*), the buyer-side orchestrator that walks an advertiser brief through the AdCP media buy workflow: inventory discovery, creative requirements, audience signals, a media plan for human approval, account and governance setup, spend authorization, booking, delivery reporting, and the plan audit trail. It holds no protocol tools of its own; every request goes to the external AdCP reference buyer, wired in by Phase 9 exactly as it was for `AgencyAgent`. The AdCP demo tab is a 12-step walkthrough for this agent, written in plain advertiser language.
> - **Consolidated specialist roster.** Duplicate specialists were folded into one agent each (see the breaking changes below), `PublisherMediaPlanningAgent` was renamed `MediaPlanWorkflowAgent` (*Media Plan Workflow Agent*), and `AdFabricAgent` no longer routes to two agent names that did not exist.
> - **Demo UI fixes.** After an email and password sign-in, the page now reloads so configuration loads with credentials, instead of failing the first call. Signed-out visitors no longer briefly appear signed in. Timeline cards stay inside their container and stack in one column at 768px and below.
>
> ### Breaking changes from v3
>
> These affect an existing v3 deployment or its tooling. Redeploying v4 over a v3 stack without reading them can fail or replace resources.
>
> - **The seller database password parameter must be a `SecureString`.** The seller storage stack now reads it with `{{resolve:ssm-secure:...}}`, which cannot read a plain `String` parameter. v3 created `/ad-seller/db-password` as a `String`, so an existing v3 parameter must be recreated as a `SecureString` with the same value before you redeploy. `external-agents/seller-agent/infra/aws/agentcore/deploy.sh` now creates it as a `SecureString` and reads it with `--with-decryption`.
> - **`--cleanup` now includes the AdCP agents and asks for confirmation.** It runs the AdCP teardown first and prompts once to confirm and once about the KMS key. A script that ran `--cleanup` unattended in v3 will now stop at those prompts. The step numbers in the cleanup output also shifted by one.
> - **Reloading the AdCP buyer UI signs you out.** Cognito tokens are held in memory instead of `sessionStorage`, and the refresh token is no longer kept. The runtime session ID is also cleared on load, so the next user to sign in does not continue the previous user's conversation.
> - **Redis in-transit encryption is enabled for the buyer and seller CloudFormation stacks.** `REDIS_URL` now uses `rediss://`. Enabling TLS on an existing ElastiCache cluster can replace the cache. The Terraform modules and docker-compose files still use `redis://`.
> - **The seller database password is resolved through an `ssm-secure` dynamic reference.** The `DBMasterPasswordSSMParam` parameter in the seller storage stack is now a plain string holding the SSM parameter name, so the password value no longer appears as a stack parameter. The seller network stack also declares explicit egress rules on all four security groups.
> - **The image Lambdas have a narrower DynamoDB policy.** `dynamodb:*` on all resources was replaced with the operations each Lambda calls, scoped to `GeneratedContentTable`.
> - **The demo Flask servers bind to `127.0.0.1` with debug off.** Set `CAMPAIGN_DEMO_HOST`, `CAMPAIGN_DEMO_DEBUG`, `DASHBOARD_HOST`, or `DASHBOARD_DEBUG` to opt in to the old behavior.
> - **Seven agents removed, six folded, one renamed.** `AgencyAgent`, `AdvertiserAgent`, `PublisherAgent`, `SignalAgent`, `VerificationAgent`, `MeasurementAgent`, and `IdentityAgent` are gone from `global_configuration.template.json`, the instruction library, agent cards, and visualizations; `CampaignAgent` takes their place. Folded into a surviving counterpart: `AdFormatSelectorAgent` into `FormatStrategyOptimizerAgent`, `WeatherImpactAgent` into `WeatherAgent` (which now carries the live weather lookup and `weatherAPIKey`), `AudienceStrategyAgent` into `AudienceIntelligenceAgent`, `BidSimulatorAgent` into `BidOptimizationAgent`, `CampaignArchitectureAgent` into `CampaignOptimizationAgent`. `PublisherMediaPlanningAgent` is now `MediaPlanWorkflowAgent`. Anything that addressed the old names (saved prompts, `@AgentName` mentions, `invoke_agent` calls through the Quick Gateway, custom tab configs, your own `global_configuration.json`) must use the new ones. `wire_adcp_agents.py` and `cleanup_adcp_agents.py` wire the AdCP buyer into `CampaignAgent` and `MediaPlanningAgent`; a config that still carries `AgencyAgent` is skipped with a warning.
> - **The AAMP tab is served by `MediaPlanningAgent`.** It already carried the `AAMPBuyerAgent` route; `AgencyAgent` was the only other caller. The Quick Suite marketplace skill and the AAMP docs now address `MediaPlanningAgent`.
> - **Tab configurations changed.** The old seven-agent "Agency & Advertiser" tab is gone and the AdCP tab's scenarios were rewritten for `CampaignAgent`. `bedrock-adtech-demo/src/assets/tab-configurations.json` is now an exact copy of `synthetic_data/configs/tab-configurations.json`, which is the file the deploy scripts upload. A running stack keeps the old tabs until you run `python scripts/upload_tab_configs_to_dynamodb.py --force` and re-upload the global configuration and instruction library (Phases 6 and 7, or a full redeploy).
>
> ### Known gaps
>
> - `chromadb` 1.5.9 (pulled in by `crewai`) has no patched release.
> - `opentelemetry-api` in the governance agent stays at 1.44.0 because `aws-opentelemetry-distro` 0.21.0 pins it exactly.
> - The `bedrock-adtech-demo` Angular 17 Dependabot alerts need an upgrade past Angular 19.2.25.

> ## v3 release notes
>
> These notes describe the v3 release, kept for reference. If you have a working v2 deployment and are not ready to move, stay on the [**`v2`**](https://github.com/aws-solutions-library-samples/guidance-for-advertising-agents-on-aws/tree/v2) branch. It is unchanged.
>
> ### What v3 adds
>
> - **Access from AI desktop apps (optional)** — a new opt-in Phase 13 deploys an MCP Gateway that exposes the agents as tools to Amazon Quick Suite, Kiro, and Claude Desktop. Add `--deploy-quick-gateway`. See [`docs/QUICK_SETUP_GUIDE.md`](docs/QUICK_SETUP_GUIDE.md).
> - **Quick Suite skill definitions** — ready-made guided flows for media planning and deal negotiation, under [`quick-skill/`](quick-skill/).
> - **Federated sign-in (optional)**: sign-in with SSO through any OIDC provider (Okta, Microsoft Entra ID, Ping, or your own), alongside email and password. The deploy registers the provider in the Cognito user pool from `--sso-*` flags, and no identity provider details are in the application code. See [`docs/SSO_SETUP_GUIDE.md`](docs/SSO_SETUP_GUIDE.md).
> - **Agent instruction versioning** — append-only version snapshots with a version dropdown in the agent editor. Selecting a version loads it; saving publishes a new version rather than rewinding.
> - **AdCP reference agents, deployable end to end (optional)** — a new opt-in **Phase 9** deploys a complete AdCP 3.1 ecosystem from [`external-agents/adcp/`](external-agents/adcp/): a reference **buyer** (with its own React UI, on two runtimes — HTTP for the UI, A2A for other agents), a reference **seller**, and a reference **governance** agent that mints KMS-signed intent tokens. Add `--deploy-adcp`. The buyer is wired into `CampaignAgent`, replacing the removed AdCP MCP Gateway with peer-to-peer AdCP over A2A and MCP rather than flattened gateway tool calls. See [AdCP Reference Agents](#10-adcp-reference-agents-optional).
> - **External agents decoupled from AgentCore** — hosting, wire protocol, and authentication are now independent (`agent_hosting` / `agent_protocol` / `agent_endpoint`), so an external agent can be a non-AgentCore endpoint and authentication no longer determines the invocation path.
>
> ### ⚠️ Breaking changes from v2
>
> - **Deployment phases were renumbered.** If you script `--resume-at`, the numbers have moved: configs→S3 is 6, DynamoDB 7, **AAMP 8**, **AdCP 9 (new)**, **AgentCore agents 10**, **UI config 11**, **warmup 12**, **Quick Gateway 13**. Both optional external-agent phases now run *before* the AgentCore deploy, because the AgentCore agents read their configuration at deploy time and cannot see an agent wired in after them. See the phase list under [Deployment Steps](#deployment-steps).
> - **The AdCP MCP Gateway has been removed.** `deploy_adcp_gateway.py`, `adcp_tool_schema.json`, `lambda/adcp_mcp_handler.py`, and the agent-side `adcp_tools.py` / `adcp_mcp_client.py` are deleted, along with the 8 gateway-backed tools and their declarations on `AgencyAgent`, `PublisherAgent`, `SignalAgent`, `VerificationAgent`, `MeasurementAgent`, and `IdentityAgent`. Teardown is retained, so `--cleanup` still removes a gateway left over from a pre-v3 deployment instead of leaving it billing.
> - **AAMP is now opt-in rather than automatic.** Use `--deploy-aamp` to include it or `--skip-aamp` to exclude it. The interactive prompt defaults to No, and it is skipped entirely in non-interactive runs. Its default model is now `bedrock/global.anthropic.claude-sonnet-5-5`, and AAMP runtime names are capped at 26 characters to stay within the CloudWatch Logs delivery name limit.
> - **`agentcore/deployment/agent/global_configuration.json` is no longer tracked in the repository.** It is generated from `global_configuration.template.json` when absent and is gitignored. If you previously edited the tracked file, edit the template or the generated file instead — a fresh clone will not contain it.
>
> If you are upgrading from v1, review [`docs/ARCHITECTURE_UPGRADE_V2.md`](docs/ARCHITECTURE_UPGRADE_V2.md) for the v1 → v2 changes as well.

This guidance demonstrates how to deploy a comprehensive agentic application for advertising workflows using Amazon Bedrock AgentCore. The solution showcases advanced multi-agent collaboration across the entire advertising value chain - from strategic media planning and audience targeting to real-time bid optimization and publisher revenue management.

## Table of Contents 

1. [Overview](#overview)
    - [Architecture](#architecture)
    - [Cost](#cost)
2. [Prerequisites](#prerequisites)
    - [Operating System](#operating-system)
    - [AWS Account Requirements](#aws-account-requirements)
    - [Service Limits](#service-limits)
    - [Supported Regions](#supported-regions)
3. [Deployment Steps](#deployment-steps)
4. [Deployment Validation](#deployment-validation)
5. [Running the Guidance](#running-the-guidance)
6. [Customizing the Demo](#customizing-the-demo)
7. [Next Steps](#next-steps)
8. [Cleanup](#cleanup)
9. [FAQ, known issues, additional considerations, and limitations](#faq-known-issues-additional-considerations-and-limitations)
10. [Notices](#notices)
11. [Authors](#authors)

## Overview 

This guidance demonstrates how to deploy a comprehensive agentic application for advertising workflows using Amazon Bedrock AgentCore. The solution showcases advanced multi-agent collaboration across the entire advertising value chain - from strategic media planning and audience targeting to real-time bid optimization and publisher revenue management.

![Agents for Advertising - Ad Load Optimization Simulation](assets/agents_demo.gif)

**Advertising Industry Challenge**
Modern advertising requires intelligent coordination across multiple specialized domains:
- **Strategic Media Planning**: Campaign strategy, audience targeting, channel mix optimization, and campaign architecture
- **Tactical Bid Optimization**: Brand safety analysis, contextual targeting, bid optimization, and creative selection with AI image generation
- **Publisher Monetization**: Ad load optimization, inventory forecasting, campaign timing, and revenue format selection

This guidance provides an agentic solution that delivers:
- **Multi-Agent Application**: 21+ specialized AI agents with intelligent orchestration across 4 orchestrator agents and 17+ specialist agents
- **AgentCore Container Runtime**: All agents deployed using Amazon Bedrock AgentCore for enhanced capabilities including persistent memory, multi-agent coordination, and external API integration
- **Interactive Demo Interface**: Angular-based UI with real-time agent collaboration visualization, auto-generated charts and metrics, and a Nova Sonic voice interface
- **DynamoDB-Backed Agent Configuration**: Full CRUD management of agent configs (instructions, cards, visualization maps) through a dedicated UI, with DynamoDB-first storage and S3 fallback
- **Cost-Optimized Model Assignment**: Intelligent foundation model selection based on task complexity
- **Real-Time Creative Generation**: Amazon Nova Canvas integration for dynamic image creation
- **UI-Generated Visualizations**: Automatic detection and rendering of visualization-worthy data from agent responses (allocations, timelines, metrics, channels, and more)
- **Access from AI Desktop Apps (Optional)**: An MCP Gateway exposes the agents as tools to **Amazon Quick Suite** (web and desktop), **Kiro** and **Claude Desktop**, so business users can reach the agents from where they already work — no AWS CLI, no terminal. Ships with ready-made Quick Suite **skill definitions** for guided media planning and deal negotiation flows
- **Federated Sign-In (Optional)**: Sign-in with SSO through any OIDC identity provider (Okta, Microsoft Entra ID, Ping, or your own), alongside the default email and password sign-in. The deploy script registers the provider in the Cognito user pool from `--sso-*` flags, so no identity provider details are in the application code

### Architecture

![Architecture](assets/architecture2.drawio.svg)

**Key Architecture Components:**
- **4 Orchestrator Agents**: Media Planning, Campaign Optimization, Yield Optimization, and Inventory Optimization
- **17+ Specialist Agents**: Audience Intelligence, Audience Strategy, Timing Strategy, Format Strategy, Channel Mix, Campaign Architecture, Creative Selection, Ad Load Optimization, Media Plan Compiler, Weather Impact, Current Events, Contextual Analysis, Bid Optimization, Bid Simulator, Ad Format Selector, Events, and more
- **1 Knowledge Base**: With 1 data source covering campaign intelligence, audience strategy, brand and content safety, performance analytics, and inventory & yield optimization across multiple subdirectories
- **Shared Memory System**: Unified context across all agents enabling sophisticated cross-domain decision making
- **DynamoDB Agent Configuration**: Centralized agent config management (instructions, cards, visualization maps, global config) stored in DynamoDB with S3 fallback, enabling runtime CRUD operations from the UI
- **Agent Management UI**: Full create, edit, and delete interface for agent configurations — including model selection, instructions, visualization mappings, MCP server configs, and team assignments
- **Visualization Analyzer**: Automatic detection of visualization-worthy data in agent responses, rendering charts, allocations, timelines, and metrics in the UI
- **Nova Sonic Voice Interface**: Real-time speech-to-speech agent interaction using Amazon Nova Sonic with bidirectional streaming, tool-use routing, and turn management
- **External API Integration**: Real-time data from weather services, social media platforms, and competitive intelligence feeds
- **External A2A Agents**: Optionally deploy standalone agents (e.g. AdCreationAgent, AAMP Seller Agent) to their own AgentCore runtime, invoked by the main agents over the A2A protocol with IAM, Cognito OAuth, or static Bearer Token inbound auth (see [`external-agents/`](external-agents/README.md))
- **AdCP Reference Ecosystem (Optional)**: A self-contained [AdCP 3.1](https://docs.adcontextprotocol.org) buyer/seller/governance trio in [`external-agents/adcp/`](external-agents/adcp/), deployed by Phase 9 onto four AgentCore runtimes with its own Cognito user pool. The buyer runs the buy journey (discover inventory → check governance → book a media buy) and is reachable from `CampaignAgent` via `invoke_specialist`; the seller and governance agents are MCP services the buyer calls internally. Governance decisions are signed with a KMS asymmetric key and verified against a published JWKS (see [AdCP Reference Agents](#10-adcp-reference-agents-optional))
- **Invocation Notification Hook**: Optionally configure any agent to fire a webhook notification (fire-and-forget, no response awaited) to an external endpoint every time it's invoked with a real user prompt — useful for driving an external display, log sink, or workflow trigger
- **Quick MCP Gateway (Optional)**: An AgentCore MCP Gateway fronting a single Lambda target, exposing four tools — `list_agents`, `get_agent_schema`, `invoke_agent` and `get_agent_conversation`. Inbound auth is a Cognito JWT authorizer scoped to one app client. Long-running orchestrator calls fall back to an async polling pattern so MCP clients are never left waiting on a timeout (see [Quick MCP Gateway](#11-quick-mcp-gateway-optional))
- **Quick Suite Skills**: Uploadable skill definitions in [`quick-skill/`](quick-skill/) that drive guided demo flows — a full platform skill, a media planning assistant with an RFP response flow, and a 3-step AAMP deal negotiation walkthrough
- **Cognito Federated Identity (Optional)**: An OIDC identity provider and a hosted UI domain on the existing user pool, created by the core stack from deploy-time settings. The browser signs in through the hosted UI with the authorization code flow, PKCE and state (see [Enabling SSO](#12-enabling-sso-optional))

### Cost 

_You are responsible for the cost of the AWS services used while running this Guidance. As of July 2026, the cost for running this Guidance with the default settings in the US East (N. Virginia) region is approximately $373.86 per month, assuming daily usage (see cost breakdown for details). All three optional phases are opt-in and none is deployed unless you ask for it; with all three skipped the figure is approximately $371.31._

The AgentCore deployment model provides cost advantages through:
- **Pay-per-use container runtime**: Only pay when agents are actively processing requests
- **Shared infrastructure**: Multiple agents share the same AgentCore runtime reducing overhead
- **Optimized model usage**: Intelligent foundation model assignment (Claude Sonnet 5.5 for orchestrators, with the option to switch specialists to Claude Haiku 5.5 for further cost savings)
- **Dynamic scaling**: Container-based agents scale automatically based on demand

**Cost of the optional capabilities.** None is deployed unless you opt in:

- **AdCP reference agents (Phase 9)** is the most expensive optional phase, and the only one with a
  standing cost that does not fall to zero when idle: **roughly $2.45/month**. Four AgentCore
  runtimes bill per session, so they are $0 idle, and the three DynamoDB tables and two CloudFront
  distributions round to $0 at demo scale. What actually bills is a **KMS asymmetric signing key**
  ($1.00/month — the governance agent will not start without one), a **Secrets Manager** secret for
  the machine-to-machine client ($0.40/month), and the **ECR** images for its runtimes (up to
  ~$1.00/month, and this is the line that creeps: every redeploy pushes a new image and old ones
  persist without a lifecycle policy). Usage adds roughly **$0.22 per buyer conversation**, ~99% of
  which is Bedrock tokens. `--cleanup` removes all of it except the KMS key, which it asks about
  separately because scheduling a key for deletion is irreversible; see [Cleanup](#cleanup).
- **Quick MCP Gateway (Phase 13)** adds a gateway priced per API call — `InvokeTool` at $5 per
  million and gateway operations such as `ListTools` and health checks — plus one Lambda. With
  four tools, no semantic-search indexing, and demo-scale usage, this is cents per month.
- **Federated sign-in (SSO)** adds an OIDC identity provider and a hosted UI prefix domain to the
  Cognito user pool the stack already has. Neither has a charge. The client secret lives in a
  Secrets Manager secret you create, at $0.40 per month. Federated users count toward Cognito
  monthly-active-user pricing, which has a smaller free tier for OIDC and SAML users than for
  native user-pool users: $0 at demo scale, and worth knowing if you scale the number of sign-ins.
- **Quick Suite skills** are markdown files uploaded through the Quick UI. No AWS cost.

_We recommend creating a [Budget](https://docs.aws.amazon.com/cost-management/latest/userguide/budgets-managing-costs.html) through [AWS Cost Explorer](https://aws.amazon.com/aws-cost-management/aws-cost-explorer/) to help manage costs. This estimate reflects the AWS services and configuration in the current architecture; you are encouraged to review newer AWS services or features that may offer more cost-effective ways to run this workload and to apply them as optimizations. The repository maintainers periodically update this Guidance to reflect updated best practices. For full details, refer to the pricing webpage for each AWS service used in this Guidance._

### Sample Cost Table 

The following table provides a sample cost breakdown for deploying this Guidance with the default parameters in the US East (N. Virginia) Region for one month.

| AWS service | Dimensions | Monthly Cost [USD] |
| ----------- | ------------ | ------------ |
| Amazon Bedrock Foundation Models | Claude Sonnet 5.5 (orchestrators) + Haiku 5.5 (specialists) reasoning across a 31-agent call graph; average 4 conversation turns per session, ~10 LLM prompts per turn (specialist fan-out via `invoke_specialist`), average 1.5 sessions a day | $32.00 |
| Amazon Bedrock AgentCore | AgentCore Runtime (container invocations) and AgentCore Memory (short-term + summary/semantic); average session duration of 45 minutes | $24.00 |
| AdCP reference agents (KMS + Secrets Manager + ECR + S3) | **Optional (Phase 9)** — the standing cost of the AdCP ecosystem in `external-agents/adcp/`. One KMS asymmetric signing key for governance intent tokens ($1.00), one Secrets Manager secret for the M2M client ($0.40), ECR images for its 4 runtimes and the revocations Lambda (≤$1.00), S3 (<$0.05). The 4 AgentCore runtimes, 3 DynamoDB tables and 2 CloudFront distributions are $0 idle. Usage adds ~$0.22 per buyer conversation on top, almost entirely Bedrock tokens. **$0.00 if the phase is skipped**; `--cleanup` removes everything but the KMS key, which it asks about separately | $2.45 |
| Amazon Bedrock AgentCore Gateway | **Optional (Phase 13)** — Quick MCP Gateway. Priced per API call: `InvokeTool` at $5 per million, plus gateway operations (`ListTools`, health checks). 4 tools registered from a static schema, so no semantic-search indexing charge. Demo-scale Quick Suite, Kiro and Claude Desktop use. **$0.00 if the phase is skipped** | $0.10 |
| Amazon Bedrock — Nova Sonic (voice) | Bidirectional speech-to-speech streaming for the voice interface, priced per minute of audio in/out; occasional demo use | $6.00 |
| Amazon Bedrock — Image models (Nova Canvas / SD 3.5) | Creative generation via the asynchronous image pipeline | $3.00 |
| Amazon OpenSearch Serverless | Knowledge base vector collection, indexing and search OCUs (dominant fixed cost) | $219.00 |
| Amazon DynamoDB | 4 on-demand (pay-per-request) tables: AgentConfig (instructions, cards, visualization maps, global/tab config), ImageStatus (async job state), Visualizations (maps + templates), and AgentProgress (transient cross-agent progress milestones, TTL-expired — a few writes and reads per external-agent request, which does not move this figure); config read on every agent invocation | $70.31 |
| Amazon S3 | 4 buckets: knowledge base source data (5GB), UI static hosting (OAC), generated content, and services bucket | $3.00 |
| AWS Lambda | Pipeline and MCP tool-target functions: creative image request, async image processor, demo user custom resource, and the `a4a-mcp-handler` MCP target behind the optional Quick Gateway. The MCP handler is deployed with every stack but is only invoked when Phase 13 is enabled, so it contributes nothing to this figure otherwise | $2.50 |
| AWS WAF | Web ACL with AWS common managed rule set fronting the CloudFront distribution | $6.00 |
| Amazon CloudWatch | AgentCore observability — logs, metrics, and traces | $5.00 |
| AWS CloudFront | Global content delivery for the demo interface | $0.50 |
| Amazon Cognito | User Pool + Identity Pool for authentication and, when SSO is on, an OIDC identity provider and a hosted UI prefix domain (neither has a charge). Within free tier at demo scale. Note that federated OIDC/SAML monthly active users have a smaller free tier than native user-pool users | $0.00 |
| AWS Systems Manager | Parameter Store standard parameters for runtime config, plus a `SecureString` holding the Quick Gateway app-client secret (AWS-managed key, no charge). Additional authenticated connections (bearer-token notification hooks, A2A credential providers) add SSM SecureString / Secrets Manager charges — see the Invocation Notification Hook cost note | $0.00 |
| **Total** | Includes all three optional capabilities at demo scale. Skipping Phase 9 brings this to ~$371.41; skipping both Phase 9 and Phase 13 brings it to ~$371.31 | **~$373.86** |

## Prerequisites 

### Operating System 

These deployment instructions are optimized to work on **Amazon Linux 2023 AMI**, **Ubuntu 20.04+**, and **macOS**. Deployment on other operating systems may require additional steps.

**Required packages:**
- **Python 3.10+** for deployment automation scripts (automatically managed by deployment script)
- **AWS CLI 2.32+** configured with appropriate permissions (required for bedrock-agentcore-control service)
- **Docker 20.10+** for AgentCore container builds (optional - only needed for custom agent development)
- **Node.js 22+** (LTS) for Angular demo UI (optional - only needed for UI development)
- **jq** for JSON processing (auto-installed by deployment script if missing)

**Install commands for Amazon Linux 2023:**
```bash
# Update system
sudo yum update -y

# Install Python 3.10+ (usually pre-installed)
sudo yum install -y python3 python3-pip python3-venv

# Install AWS CLI v2
curl "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o "awscliv2.zip"
unzip awscliv2.zip
sudo ./aws/install

# Install Docker (optional - for custom agent development)
sudo yum install -y docker
sudo systemctl start docker
sudo systemctl enable docker
sudo usermod -a -G docker $USER

# Install Node.js (optional - for UI development)
curl -fsSL https://rpm.nodesource.com/setup_22.x | sudo bash -
sudo yum install -y nodejs
```

**Install commands for Ubuntu:**
```bash
# Update system
sudo apt update && sudo apt upgrade -y

# Install Python 3.10+ and venv
sudo apt install -y python3 python3-pip python3-venv

# Install AWS CLI v2
curl "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o "awscliv2.zip"
unzip awscliv2.zip
sudo ./aws/install

# Install Docker (optional)
sudo apt install -y docker.io
sudo systemctl start docker
sudo systemctl enable docker
sudo usermod -a -G docker $USER

# Install Node.js (optional)
curl -fsSL https://deb.nodesource.com/setup_22.x | sudo -E bash -
sudo apt install -y nodejs
```

**Install commands for macOS:**
```bash
# Install Homebrew if not already installed
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"

# Install required packages
brew install python@3.12 awscli jq

# Install Docker Desktop (optional)
brew install --cask docker

# Install Node.js (optional)
brew install node@22
```

### AWS Account Requirements

This deployment requires the following AWS account setup:

**Required AWS Services:**
- **Amazon Bedrock AgentCore** runtime enabled in your region
- **Amazon Bedrock Foundation Models** access (Claude Sonnet 5.5, Claude Haiku 5.5, Nova Canvas)
- **Amazon Bedrock Knowledge Bases** for vector search capabilities
- **Amazon S3** for data storage, static hosting, and generated content
- **Amazon OpenSearch Serverless** for knowledge base vector search
- **AWS Lambda** for action groups and configuration management
- **Amazon DynamoDB** for configuration data and session management
- **Amazon ECR** for container image storage
- **AWS CloudFront** for global content delivery
- **AWS Cognito** for user authentication

**Required IAM Permissions:**
The deployment user/role needs comprehensive permissions. Here's the minimum required policy:

```json
{
    "Version": "2012-10-17",
    "Statement": [
        {
            "Effect": "Allow",
            "Action": [
                "bedrock:*",
                "bedrock-agent:*",
                "bedrock-agentcore:*",
                "s3:*",
                "opensearch:*",
                "lambda:*",
                "dynamodb:*",
                "ecr:*",
                "cloudfront:*",
                "cognito-idp:*",
                "iam:CreateRole",
                "iam:DeleteRole",
                "iam:AttachRolePolicy",
                "iam:DetachRolePolicy",
                "iam:PassRole",
                "iam:GetRole",
                "iam:ListRolePolicies",
                "iam:ListAttachedRolePolicies",
                "cloudformation:*",
                "ssm:GetParameter",
                "ssm:PutParameter",
                "ssm:DeleteParameter"
            ],
            "Resource": "*"
        }
    ]
}

```

### Service Limits

**Critical service limits that may require increases:**
- **Amazon Bedrock AgentCore**: Default limit of 10 concurrent containers per region (may need increase for large deployments)
- **Amazon Bedrock Foundation Models**: 
  - Claude Sonnet 5.5: 40,000 tokens/minute (recommended for orchestrator and specialist agents)
  - Claude Haiku 5.5: 40,000 tokens/minute (optional lower-cost alternative for specialist agents)
  - Nova Canvas: 5 images/minute (for creative generation)
- **Amazon OpenSearch Serverless**: Default limit of 50 collections per account
- **AWS Lambda**: Concurrent execution limit (default 1,000)
- **Amazon S3**: No specific limits for this use case
- **Amazon DynamoDB**: Default limits are sufficient for this guidance

**To request limit increases:**
1. Navigate to [AWS Service Quotas](https://console.aws.amazon.com/servicequotas/)
2. Search for the specific service and quota
3. Submit increase request with business justification
4. For Bedrock model access, use the Bedrock console → Model access page

### Supported Regions

This Guidance is optimized for regions with full Amazon Bedrock AgentCore support:
- **US East (N. Virginia)** - us-east-1 (Recommended - most comprehensive model availability)
- **US West (Oregon)** - us-east-1 (Full AgentCore and model support)
- **Europe (Ireland)** - eu-west-1 (AgentCore available, check model availability)

**Important Notes:**
- **AgentCore Availability**: AgentCore runtime availability varies by region. The deployment script automatically handles region-specific configurations.
- **Model Availability**: Foundation model availability (Claude, Nova) varies by region. Ensure your target region supports the required models.
- **Default Configuration**: The deployment script defaults to `us-east-1` but can be configured for any supported region.

**To check current regional support:**
- Amazon Bedrock AgentCore: Check the [Amazon Bedrock User Guide](https://docs.aws.amazon.com/bedrock/latest/userguide/bedrock-regions.html)
- Foundation Models: Check model availability in the Bedrock console for your target region

## Deployment Steps 

The deployment process uses a single comprehensive script that handles all infrastructure, AgentCore containers, knowledge bases, and UI configuration automatically in 11 phases:

1. **Phase 1**: Check service quota prerequisites
2. **Phase 2**: Deploy infrastructure (Core: S3, OpenSearch, Cognito; Services: Lambda, DynamoDB)
3. **Phase 3**: Deploy Lambda functions and migrate visualization data
4. **Phase 4**: Deploy knowledge bases with organized data sources
5. **Phase 5**: Sync data sources (start ingestion jobs)
6. **Phase 6**: Upload agent configurations to S3
7. **Phase 7**: Upload agent configurations to DynamoDB
8. **Phase 8**: Deploy AAMP agents _(**optional, opt-in** — you are prompted; see [AAMP Agents](#9-aamp-agents-optional))_
9. **Phase 9**: Deploy AdCP agents _(**optional, opt-in** — you are prompted; reference buyer + its UI, reference seller, reference governance — see [AdCP Reference Agents](#10-adcp-reference-agents-optional))_
10. **Phase 10**: Deploy AgentCore agents
11. **Phase 11**: Generate UI configuration
12. **Phase 12**: Warm up agent runtimes _(after the optional, opt-in external A2A agents step below, so it also warms any external runtimes and never targets agents that are deployed later)_
13. **Phase 13**: Deploy Quick MCP Gateway _(**optional, opt-in** — you are prompted; see [Quick MCP Gateway](#11-quick-mcp-gateway-optional))_

> **Note:** Between Phase 11 and Phase 12 the script runs the **optional, opt-in external A2A agents** step (it prompts in interactive mode and is skipped with `--skip-confirmations`). It is not one of the numbered phases — see [External Agents (A2A)](#7-external-agents-a2a). Warmup (Phase 12) deliberately runs after it.

> **Note:** Phase 9 deploys the optional AdCP reference agents from `external-agents/adcp/`. An earlier layout had the AdCP MCP Gateway at this number. The gateway has been **removed** — AdCP is now served by peer agents speaking the protocol directly, and nothing in the deployment provisions, configures, or looks for a gateway. `--cleanup` still removes a gateway left over from a deployment made before the removal. See [AdCP Reference Agents](#10-adcp-reference-agents-optional).

#### Phase numbering changed

The optional external-agent phases now run **before** the AgentCore deploy, because the AgentCore
agents read their configuration at deploy time and could not see a pair deployed after them. Phases
1–7 are unchanged. If you have a `--resume-at` value in a script or shell history, remap it:

| Phase | Old | New |
|---|---|---|
| Deploy AAMP agents (optional) | 9 | **8** |
| Deploy AdCP agents (optional) | — | **9** (new) |
| Deploy AgentCore agents | 8 | **10** |
| Generate UI configuration | 10 | **11** |
| Warm up agent runtimes | 11 | **12** |
| Deploy Quick MCP Gateway (optional) | 12 | **13** |

`--resume-at` accepts 1–13.

### Prerequisites Setup

#### 1. **Clone the repository**
```bash
git clone <repository-url>
cd <repository-name>
```

#### 2. **Configure AWS credentials**
```bash
# Configure a new AWS profile
aws configure --profile rtbag
```

  You'll be prompted for:
  - AWS Access Key ID
  - AWS Secret Access Key
  - Default region (e.g., us-east-1)
  - Default output format (json recommended)

**Option 1: Configure named profile**
```bash
# Option 1: Configure named profile (recommended)
aws configure --profile agnts4ad
# Enter your AWS Access Key ID, Secret Access Key, and preferred region (us-east-1)
```
**Option 2: Configure named profile**
```bash
# Option 2: Configure default profile
aws configure
# Enter your AWS Access Key ID, Secret Access Key, and preferred region
```

#### 3. **Verify AWS access**
```bash
# Test with named profile
aws sts get-caller-identity --profile agnts4ad

# Test with default profile (if using default)
aws sts get-caller-identity
```

#### 4. **Start Docker daemon**

Ensure Docker is running. If it isn't, you can use the below commands to start it.

  **On macOS (if using Docker Desktop)**
  ```bash
  # Start Docker Desktop application, or:
  open -a Docker

  # Verify Docker is running
  docker --version
  docker info
  ```

  **On Linux (Amazon Linux, Ubuntu)**
  ```bash
  sudo systemctl start docker
  sudo systemctl enable docker

  # Verify Docker is running
  docker --version
  docker info
  ```

**Note:** The deployment script builds and pushes the AgentCore container image to Amazon ECR, which requires Docker to be running.

### Solution deployment
#### 5. **Deploy all components**

Execute the following command with the appropriate variables:

```bash
# Deploy with required configurations. REVIEW and UPDATE the variables as needed
./scripts/deploy-ecosystem.sh \
  --stack-prefix a4a \
  --region us-east-1 \
  --profile agnts4ad \
  --demo-email user@example.com \
  --skip-confirmations true
```

The deployment script automatically handles:
- **Phase 1**: Check service quota prerequisites
- **Phase 2**: Deploy infrastructure (Core: S3, OpenSearch, Cognito; Services: Lambda, DynamoDB)
- **Phase 3**: Deploy Lambda functions and migrate visualization data
- **Phase 4**: Deploy knowledge bases with organized data sources
- **Phase 5**: Sync data sources (start ingestion jobs)
- **Phase 6**: Upload agent configurations to S3
- **Phase 7**: Upload agent configurations to DynamoDB
- **Phase 8**: Deploy AAMP agents _(optional, opt-in — skipped by `--skip-confirmations`)_
- **Phase 9**: Deploy AdCP agents _(optional, opt-in — skipped by `--skip-confirmations`)_
- **Phase 10**: Deploy AgentCore agents
- **Phase 11**: Generate UI configuration
- **Phase 12**: Warm up agent runtimes _(after the optional external A2A agents step)_
- **Phase 13**: Deploy Quick MCP Gateway _(optional, opt-in — skipped by `--skip-confirmations`)_

If you are partially through the deployment process and want to recover from an error, use below configurations for the deployment script so that it handles idempotency. You can find the unique Id from a config file that the script creates during the initial run, ex: `.unique-id-a4a-us-east-1`. The name of the file depends on stack-prefix and region.

```bash
# ReDeploy with required configurations. REVIEW and UPDATE the variables as needed. Refer to list below for resume-at phase description
# Phase 1: Check service quota prerequisites
# Phase 2: Deploy infrastructure (Core: S3, OpenSearch, Cognito; Services: Lambda, DynamoDB)
# Phase 3: Deploy Lambda functions and migrate visualization data
# Phase 4: Deploy knowledge bases with organized data sources
# Phase 5: Sync data sources (start ingestion jobs)
# Phase 6: Upload agent configurations to S3
# Phase 7: Upload agent configurations to DynamoDB
# Phase 8: Deploy AAMP agents (optional, opt-in — add --deploy-aamp to include it)
# Phase 9: Deploy AdCP agents (optional, opt-in — add --deploy-adcp to include it)
# Phase 10: Deploy AgentCore agents
# Phase 11: Generate UI configuration
# Phase 12: Warm up agent runtimes (after the optional external A2A agents step)
# Phase 13: Deploy Quick MCP Gateway (optional, opt-in — add --deploy-quick-gateway to include it)

./scripts/deploy-ecosystem.sh \
  --stack-prefix a4a \
  --region us-east-1 \
  --profile agnts4ad \
  --demo-email user@example.com \
  --unique-id abc123 \
  --resume-at 5 \ 
  --skip-confirmations true
```

**(Optional) To update an AgentCore agent in isolation**

```bash
# Navigate to AgentCore deployment directory
cd agentcore/deployment

# Deploy specific agent
# The stack has a default agent called AdFabricAgent that loads the necessary agent's configuration in depending on the invocation's prompt. You may add more agents as needs become more divergent
./build_and_deploy.sh AdFabricAgent
```

### Get Access Information
#### 6. **From deployment outputs**
Your script will conclude with details about the URL for the Angular UI, as well as the temporary password for the demo user. You may also have received an email with the temporary credentials. If you need this in the future, you can execute the commands below. Alternatively, you can retrieve them from the CloudFormation console manually.

```bash
# Get CloudFront URL
aws cloudformation describe-stacks \
  --stack-name a4a-infrastructure-core \
  --region us-east-1 \
  --query 'Stacks[0].Outputs[?OutputKey==`UIUrl`].OutputValue' \
  --output text \
  --profile agnts4ad

# Get demo user credentials
aws cloudformation describe-stacks \
  --stack-name a4a-infrastructure-core \
  --region us-east-1 \
  --query 'Stacks[0].Outputs[?OutputKey==`DemoUserEmail`].OutputValue' \
  --output text \
  --profile agnts4ad

aws cloudformation describe-stacks \
  --stack-name a4a-infrastructure-core \
  --region us-east-1 \
  --query 'Stacks[0].Outputs[?OutputKey==`DemoUserPassword`].OutputValue' \
  --output text \
  --profile agnts4ad
```

## Deployment Validation 

**Validate successful deployment:**

1. **Check CloudFormation stacks**
   - Open AWS CloudFormation console in your deployment region
   - Verify stacks with names starting with `{stack-prefix}-infrastructure-*` show `CREATE_COMPLETE` status
   - Confirm AgentCore agent stacks are deployed successfully

2. **Validate AgentCore container deployment**
```bash
# List ECR repositories for AgentCore containers
aws ecr describe-repositories --region us-east-1 --profile agnts4ad | grep agentcore

# Check AgentCore runtime status
aws bedrock-agentcore-control list-agent-runtimes --region us-east-1 --profile agnts4ad
```

3. **Verify knowledge base**
```bash
# List deployed knowledge bases
aws bedrock-agent list-knowledge-bases --region us-east-1 --profile agnts4ad

# Check knowledge base status
aws bedrock-agent list-knowledge-bases \
  --region us-east-1 \
  --profile agnts4ad \
  --query 'knowledgeBaseSummaries[*].[name,status]' \
  --output table
```

4. **Verify UI deployment**
```bash
# Check CloudFront distribution status
aws cloudformation describe-stacks \
  --stack-name a4a-infrastructure-core \
  --region us-east-1 \
  --profile agnts4ad \
  --query 'Stacks[0].Outputs[?OutputKey==`UIUrl`].OutputValue' \
  --output text

# Verify demo user creation
aws cloudformation describe-stacks \
  --stack-name a4a-infrastructure-core \
  --region us-east-1 \
  --profile agnts4ad \
  --query 'Stacks[0].Outputs[?OutputKey==`DemoUserEmail`].OutputValue' \
  --output text
```
### Test the solution
Navigate to the user interface deployed to CloudFront, and type in "@MediaPlannerAgent, help me optimize my plan."

#### 1. Open the application
  - Open the CloudFront URL in your browser (e.g., `https://d1234567890abc.cloudfront.net`)
  - Log in using the demo credentials from above
  - **Note**: You will be prompted to change the temporary password on first login

#### 2. Navigate the interface
  - Start typing @ in the input text box at the bottom. You should see multiple agent types, including:
    - Media Planning Agent
    - Campaign Optimization Agent
    - Yield Optimization Agent
    - Inventory Optimization Agent

#### 3. Test Agent Interactions
- Each tab will have example contextual data that is appended to the user's prompt. To opt out of appending certain data, click on the context button (the list icon below the scenarios button) and uncheck specific sections of JSON content. This content can also be configured via the Tab Config view, which you will see on hover over the user's name in the top right corner.

  **Using Pre-populated Scenarios:**
  Each agent tab includes sample scenarios on the left sidebar. You can click on any of these to submit a test prompt.

  **Using Example Questions**
  For the below, type "@" to reveal agent selections for the agents below:

  *Media Planning Agent Scenarios:*
  - "Develop strategic media plan for Q4 holiday season from publisher perspective"
  - "Optimize inventory utilization and format mix for maximum yield"
  - "Analyze advertiser-publisher value alignment for automotive campaign"

  *Campaign Optimization Agent Scenarios:*
  - "Create integrated campaign strategy for product launch with $1M budget"
  - "Develop brand repositioning campaign targeting younger audience"
  - "Balance brand awareness and performance objectives for e-commerce campaign"

  *Yield Optimization Agent Scenarios:*
  - "Optimize yield for premium video inventory - current $12 CPM, target $18 CPM"
  - "Analyze competitive yield positioning and recommend pricing strategies"
  - "Develop seasonal yield optimization strategy for holiday shopping period"

  *Inventory Optimization Agent Scenarios:*
  - "Forecast inventory availability for Q1 2025 across all formats"
  - "Identify premium inventory packaging opportunities for luxury advertisers"
  - "Optimize inventory utilization and fill rate improvement strategies"

#### 4. Expected Response Features

  **Multi-Agent Orchestration:**
  - **Orchestrator agents** coordinate with **specialist agents** for comprehensive responses
  - **Parallel processing** of multiple specialist insights
  - **Synthesized recommendations** combining multiple perspectives

  **Advanced Capabilities:**
  - **Shared Memory Context**: Conversation history maintained across agent interactions
  - **Real-time Creative Generation**: Nova Canvas integration for dynamic image creation
  - **External API Integration**: Weather and social media data incorporated into responses
  - **Custom Business Logic**: Advanced algorithms for media mix modeling and yield optimization
  - **Visualization Generation**: The Visualization Analyzer automatically detects visualization-worthy data in agent responses and renders charts, allocations, timelines, channel breakdowns, and metrics dashboards in the UI
  - **Nova Sonic Voice Interface**: Real-time speech-to-speech interaction — speak to agents and hear responses via Amazon Nova Sonic with bidirectional streaming and intelligent agent routing
  - **Agent Management UI**: Create, edit, and delete agent configurations directly from the browser — changes persist to DynamoDB immediately

#### 5. Monitor Performance

**Using AgentCore Observability Dashboard:**

Amazon Bedrock AgentCore provides built-in observability features that give you real-time insights into agent performance, invocations, and system health.

**Access the Observability Dashboard:**
1. Navigate to the [Amazon Bedrock AgentCore Console](https://console.aws.amazon.com/bedrock-agentcore/)
2. Click on "Agent Runtime" to view your deployed agents
3. Select your agent runtime (e.g., "AdFabricAgent") to view its details
5. Click on the "Observability" tab to access the dashboard

**Dashboard Features:**
- **Invocation Metrics**: Real-time view of agent invocations, success rates, and error counts
- **Latency Tracking**: P50, P90, and P99 latency metrics for agent responses
- **Token Usage**: Monitor input/output tokens and associated costs
- **Error Analysis**: Detailed error logs and failure patterns
- **Agent Collaboration**: Visualize multi-agent interactions and orchestration flows
- **Memory Usage**: Track shared memory operations and context retention

**Using AWS CloudWatch (Advanced):**
```bash
# View AgentCore metrics
aws logs describe-log-groups \
  --log-group-name-prefix "/aws/bedrock/agentcore" \
  --region us-east-1 \
  --profile agnts4ad

# Monitor agent invocations
aws cloudwatch get-metric-statistics \
  --namespace AWS/Bedrock \
  --metric-name InvocationCount \
  --dimensions Name=AgentId,Value=<agent-id> \
  --start-time 2025-01-01T00:00:00Z \
  --end-time 2025-01-01T23:59:59Z \
  --period 3600 \
  --statistics Sum \
  --region us-east-1 \
  --profile agnts4ad

# View agent runtime logs
aws logs tail /aws/bedrock/agentcore/<agent-runtime-id> \
  --follow \
  --region us-east-1 \
  --profile agnts4ad
```

**Set Up CloudWatch Alarms:**
```bash
# Create alarm for high error rates
aws cloudwatch put-metric-alarm \
  --alarm-name "AgentCore-HighErrorRate" \
  --alarm-description "Alert when agent error rate exceeds 5%" \
  --metric-name ErrorRate \
  --namespace AWS/Bedrock/AgentCore \
  --statistic Average \
  --period 300 \
  --threshold 5 \
  --comparison-operator GreaterThanThreshold \
  --evaluation-periods 2 \
  --region us-east-1 \
  --profile agnts4ad
```

#### 6. Create Additional Users

```bash
# Get User Pool ID
USER_POOL_ID=$(aws cloudformation describe-stacks \
  --stack-name a4a-infrastructure-core \
  --region us-east-1 \
  --profile agnts4ad \
  --query 'Stacks[0].Outputs[?OutputKey==`UserPoolId`].OutputValue' \
  --output text)

# Create additional Cognito user
aws cognito-idp admin-create-user \
  --user-pool-id $USER_POOL_ID \
  --username newuser@example.com \
  --user-attributes Name=email,Value=newuser@example.com \
  --temporary-password TempPass123! \
  --message-action SUPPRESS \
  --region us-east-1 \
  --profile agnts4ad
```

#### 7. Test Advanced Features

**Test Shared Memory:**
1. Start conversation with Media Planning agent
2. Switch to Campaign Optimization agent in same session
3. Verify context continuity across agent interactions
4. Confirm shared memory maintains conversation state

**Test Creative Generation:**
- Ask the CreativeSelectionAgent to "generate a creative concept" or "create visual examples"
- Verify Nova Canvas integration produces relevant images
- Check that generated images appear in the UI with proper thumbnails

**Test External API Integration:**
- Ask about weather impact on campaigns
- Request social sentiment analysis
- Verify real-time data integration in responses

## Customizing the Demo

**Personalize and extend the demo application to fit your specific needs:**

### 1. Agent Configuration

  **Understanding Agent Architecture:**
  The demo includes multiple specialized agents that work together:
  - **Orchestrator Agents**: MediaPlanningAgent, MediaPlanWorkflowAgent, CampaignOptimizationAgent, YieldOptimizationAgent, InventoryOptimizationAgent, BudgetOptimizationAgent
  - **Buyer Agent**: CampaignAgent, which runs the AdCP media buy workflow through the external AdCP reference buyer
  - **Specialist Agents**: AudienceIntelligenceAgent, TimingStrategyAgent, FormatStrategyOptimizerAgent, ChannelMixOptimizationAgent, CreativeSelectionAgent, and more

  **Agent Management UI:**
  The demo includes a full CRUD interface for managing agent configurations directly from the browser. Access it via the user menu in the top-right corner. From the UI you can:
  - Create new agents with custom instructions, model configs, and visualization mappings
  - Edit existing agent properties: display name, team, description, tool agents, model config, instructions, color, MCP servers
  - Delete agents
  - Changes are persisted to DynamoDB and take effect on the next agent invocation

  **Modify Agent Instructions:**
  Agent behavior is controlled by instruction files. These can be edited in two ways:
  
  1. **Via the Agent Management UI** (recommended): Edit instructions directly in the browser with live preview
  2. **Via files**: Edit instruction files in `agentcore/deployment/agent/agent-instructions-library/` and upload to DynamoDB:

  ```bash
  # Upload local agent configs to DynamoDB
  python scripts/upload_agent_configs_to_dynamodb.py \
    --stack-prefix a4a \
    --region us-east-1 \
    --profile agnts4ad

  # After making file-based changes, redeploy the agent
  cd agentcore/deployment
  ./build_and_deploy.sh AdFabricAgent
  ```

  **Configure Agents:**
  Agent configurations are managed in DynamoDB (table: `{stack-prefix}-AgentConfig-{unique-id}`) with the following schema:
  - `INSTRUCTION#AgentName` — Agent prompt text
  - `CARD#AgentName` — Agent card JSON (display name, team, description, color)
  - `VIZ_MAP#AgentName` — Visualization map JSON
  - `GLOBAL_CONFIG` — Global configuration (model inputs, knowledge bases, colors)

  The local file `agentcore/deployment/agent/global_configuration.json` serves as the seed configuration. At runtime, the agent handler loads config from DynamoDB first, falling back to S3 and then local files.

### 2. External API Integration

  **AdCP (Ad Context Protocol):**
  AdCP is served by the reference agents in [`external-agents/adcp/`](external-agents/adcp/), which speak
  the protocol as peers rather than through a gateway. `CampaignAgent` reaches the buyer over A2A; the buyer
  reaches the seller and the governance agent over MCP:
  ```
  CampaignAgent --A2A (OAuth M2M bearer)--> AdCP reference buyer
                                              |
                                              +--MCP--> AdCP reference seller     (inventory, media buys)
                                              +--MCP--> AdCP reference governance (signed intent tokens)
  ```
  Deployed by the optional [Phase 9](#10-adcp-reference-agents-optional).

  > **The AdCP MCP Gateway has been removed.** Earlier versions provisioned an AgentCore MCP Gateway plus an
  > `adcp-handler` Lambda that exposed AdCP as MCP tool calls. No deployment phase creates them, and
  > `deploy-ecosystem.sh` no longer looks for or configures a gateway. `--cleanup` still tears down a gateway
  > left behind by a deployment made before the removal, so those resources do not keep billing.

  <a id="adcp-migration-status"></a>
  **What ships today:**

  | | Status in this repository |
  |---|---|
  | AdCP reference **buyer** | Fully deployable by Phase 9, onto **two** AgentCore runtimes from one codebase: an **HTTP** runtime serving its own React chat/journey UI, and an **A2A** runtime other agents call. Runs the buy journey and is the only AdCP runtime wired into this stack. |
  | AdCP reference **seller** | Fully deployable by Phase 9. An **MCP** service with fixed fixtures (`get_products`, `create_media_buy`, …). Called by the AdCP buyer, not by this repo's agents. |
  | AdCP reference **governance** | Fully deployable by Phase 9. An **MCP** service that mints KMS-signed intent tokens and publishes a JWKS and revocation list from its own CloudFront origin, so a seller can verify a buy was authorized. |
  | `AdCPBuyerAgent` (config entry) | Ships in `global_configuration.template.json` as an inert stub — `agent_protocol: 'a2a'`, `a2a_auth_type: 'oauth_m2m'`, empty `agent_endpoint`/`runtime_arn`, no instructions, no tools. Phase 9 fills in the ARN and the credential automatically; you do not supply an endpoint by hand. |
  | `AdCPBuyer` (config entry) | Created by Phase 9, not committed. This is the directly UI-selectable agent, carrying the resolvable A2A runtime ARN. It is configured and coloured but **absent from the UI until you add it to a tab** — see [AdCP Reference Agents](#10-adcp-reference-agents-optional). |
  | `AdCPSellerAgent` | **No longer a thing.** It was an `external-agents/AdCPSellerAgent/` directory reached through `deploy_external_agents.py`, still listed in `.gitignore` and absent from the tree. The reference seller above replaced it. Nothing references the old name. |

  There is now an end-to-end AdCP path, provided you opt into Phase 9: `CampaignAgent` →
  `invoke_specialist(agent_name="AdCPBuyerAgent")` → the buyer's A2A runtime → the seller and
  governance agents over MCP.

  <a id="mcp-tool-server-connectivity"></a>
  **MCP tool servers, and the connectivity gap:**

  An agent reaches an external tool server through the `mcp_servers` array on its config entry,
  which `agentcore/deployment/agent/shared/mcp_tools.py` turns into Strands `MCPClient` objects.
  This is **not** the same mechanism as the external-agent settings: `agent_hosting` /
  `agent_protocol` / `agent_endpoint` address a remote **agent** over A2A JSON-RPC and are read by
  the UI, while `mcp_servers` addresses a remote **tool server** over MCP. An agent holding an MCP
  connection stays a local config-based collaborator inside `AdFabricAgent`, so setting
  `agent_hosting: "external"` on one would send the UI looking for an A2A runtime that does not
  exist.

  > **No MCP server entry ships with working credentials, and no deployment phase provisions one.**
  > Both committed `mcp_servers` entries have an empty `url` — and one of them
  > (`WeatherAgent`) is `enabled: true` in that state. An empty
  > `url` makes `mcp_tools.py` log an error and return no client, and a credential exchange that
  > fails does the same, because it **fails closed** rather than connect unauthorized. Either way
  > the agent is built with no tools and nothing is raised, so a misconfigured server presents as
  > an agent that simply never uses one. Check the runtime logs for `MCP_TOOLS` before concluding
  > a tool server is reachable.

  **`CampaignActivationAgent`** is the one agent that ships expecting an external MCP tool server —
  the campaign control plane of the **Guidance for Embedding a Direct Deals Manager in Prebid on
  AWS**, which turns a media plan into live, biddable direct-sold demand in the publisher's campaign
  catalog. The `artfhouse` bid adapter offers that demand into the Prebid auction as the seat
  `artfhouse`, backed by the `artfhouse-demand` service.

  | | Status in this repository |
  |---|---|
  | Prompt | Complete, at `agentcore/deployment/agent/agent-instructions-library/CampaignActivationAgent.txt` |
  | Config entry | Ships in `global_configuration.template.json`, with its `mcp_servers` entry `enabled: false` and an empty `url` and `ssmPath` |
  | Deploy automation | **None.** No phase of `deploy-ecosystem.sh` provisions or discovers the control plane |
  | Caller wiring | **None.** No agent lists `CampaignActivationAgent` in its `tool_agent_names` |

  To connect it: write the OAuth `client_credentials` document to SSM as a `SecureString`, set
  `url` (the AgentCore invocation URL with the runtime ARN percent-encoded into the path),
  `oauthClientCredentials.ssmPath` and `enabled: true`, then add the agent to a planner's
  `tool_agent_names` and to a UI tab.

  Two settings in the committed stub are already correct and should not be changed: `transport`
  must be `http`, because the `sse` transport does not carry auth headers and fails closed with
  OAuth M2M; and `prefix` must stay empty, because a prefix renames every tool while the prompt
  names them as the server publishes them.

  One dependency detail is load-bearing: `requirements.txt` pins `mcp==1.29.0` and
  `fastmcp==3.4.7`. The `mcp` package ships two streamable-HTTP factories that are not aliases —
  `streamablehttp_client(url, headers=...)`, which `mcp_tools.py` uses to attach the bearer, and
  `streamable_http_client(url, *, http_client=...)`, which takes no `headers`. mcp 2.x keeps only
  the latter, and `fastmcp` 4.0.0 requires mcp 2.x, so letting either float resolves to a
  combination where the import fails and every MCP server is silently dropped. `bedrock-agentcore`
  independently caps mcp at `<2.0.0` and `mcp-proxy-for-aws` caps fastmcp at `<3.5`.

  Full procedure, including the credential document, the authorization properties that produce
  misleading refusals, and the verification command:
  **[`composability-documentation/integrations.md`](composability-documentation/integrations.md)**

  **WeatherImpactAnalysis Agent API Key:**
  The WeatherImpactAnalysis agent integrates with Visual Crossing Weather API to provide weather-based campaign insights. By default, the agent works with US locations, but for international locations, you'll need to configure a valid API key.

  **Steps to configure the Weather API:**

  1. **Sign up for a free API key** at [Visual Crossing Weather API](https://www.visualcrossing.com/weather-api/)

  2. **Add the API key to the configuration file:**
  ```bash
  # Edit the global configuration file
  nano agentcore/deployment/agent/global_configuration.json
  ```

  3. **Locate the WeatherAgent section** and update the `injectable_values` field:
  ```json
  {
    "agent_configs": {
      "WeatherAgent": {
        "agent_id": "WeatherAgent",
        "agent_name": "WeatherAgent",
        "injectable_values": {
          "weatherAPIKey": "your-actual-api-key-here"
        },
        ...
      }
    }
  }
  ```

  4. **Redeploy the agent** to apply the changes:
  ```bash
  cd agentcore/deployment
  ./build_and_deploy.sh AdFabricAgent
  ```

  **Note:** The free tier of Visual Crossing Weather API includes 1,000 requests per day, which is sufficient for demo and testing purposes.

### 3. Customize Knowledge Base Content

  **Add Your Own Data:**
  Replace or supplement the synthetic data with your own advertising data:

  ```bash
  # Navigate to the data directory
  cd synthetic_data/advertising-data/

  # Directory structure:
  # - audience-insights/              # Audience segmentation and behavior data
  # - campaign-intelligence/          # Campaign planning and strategy data
  # - content-safety/                 # Brand safety and content guidelines
  # - performance-analytics/          # Campaign performance metrics
  # - monetization/
  #   - inventory-yield/              # Inventory and yield optimization data
  #   - monetization/                 # Additional monetization strategies
  ```

  **Upload custom data:**
  1. Add your CSV, JSON, or text files to the appropriate subdirectory
  2. Create corresponding `.metadata.json` files to describe your data
  3. Redeploy the knowledge base:

  ```bash
  # Redeploy knowledge bases with new data
  ./scripts/deploy-ecosystem.sh \
    --stack-prefix a4a \
    --region us-east-1 \
    --profile agnts4ad \
    --resume-at 4 \
    --skip-confirmations true
  ```

### 4. Customize the User Interface

  **Modify Tab Configurations:**
  
  **Configuration Storage:**
  - **Primary Configuration (DynamoDB)**: Tab configurations are stored in the `AgentConfig` DynamoDB table under the `TAB_CONFIG` partition key. The Agent Management UI and deployment scripts write here.
  - **Seed Configuration (S3)**: `synthetic_data/configs/tab-configurations.json` is uploaded to S3 during deployment and seeded into DynamoDB. After initial deployment, edits should be made via the UI or DynamoDB directly.
  - **Fallback Configuration**: `bedrock-adtech-demo/src/assets/tab-configurations.json` loads only if both DynamoDB and S3 configurations are unavailable.
  
  **To customize the UI tabs:**
  - Use the Agent Management UI to edit tab configurations directly in the browser (recommended)
  - Or edit `synthetic_data/configs/tab-configurations.json` and re-run the DynamoDB upload script:
  ```bash
  python scripts/upload_configs_to_dynamodb.py \
    --stack-prefix a4a \
    --region us-east-1 \
    --profile agnts4ad
  ```
  
  You can:
  - Add new agent tabs
  - Modify scenario prompts
  - Customize contextual data that gets appended to user queries
  - Change tab labels and descriptions

  ![Tab Configuration](assets/tab_config.png)
  
  **Example: Customizing Context Data**
  
  Each tab can include contextual data that gets automatically appended to user prompts. This helps provide agents with relevant business context:

  ![Context Panel](assets/context.png)
  
  **Editing Context Data**
  
  You can customize what contextual information is sent with each prompt:

  ![Context Data Editor](assets/context_data_edit.png)

  **Rebuild and deploy UI changes:**
  ```bash
  cd scripts
  ./scripts/deploy-ecosystem.sh \
      --stack-prefix a4a \
      --region us-east-1 \
      --profile agnts4ad \
      --resume-at 11
  ```

### 5. Add Custom Visualizations

  Agents render visualizations (charts, timelines, allocations, KPI tiles, and more) in the UI by mapping their responses to visualization templates. The template library ships with the repo under `agentcore/deployment/agent/agent-visualizations-library/`, and each agent has a visualization map that selects which of those templates it uses.

  **Recommended: generate mappings from the Agent Management UI — no files to author.**

  You no longer need to hand-write mapping JSON or drop files into the `agent-visualization-maps/` subdirectory. Open an agent in the Agent Management UI's editor and go to the **Visualization Mappings** section:
  1. Click **Generate** (the button reads **Enhance** if the agent already has mappings).
  2. Optionally add a prompt and attach reference documents to steer the selection.
  3. Claude analyzes the agent's name, description, and instructions and proposes a mapping drawn from the available template library.
  4. Review and save — the map persists to DynamoDB (`VIZ_MAP#AgentName`) and applies on the agent's next invocation, with no redeploy required.

  **Available visualization templates include:**
  - allocations-visualization: Budget and resource distribution
  - channels-visualization: Channel performance analysis
  - segments-visualization: Audience segment breakdowns
  - timeline-visualization: Campaign schedules and milestones
  - metrics-visualization: KPI dashboards and performance metrics
  - creative-visualization: Generated creative assets
  - bar-chart / donut-chart / histogram-visualization: Generic chart types
  - adcp_*-visualization: Ad Context Protocol tool-result displays (products, media buys, delivery, governance, and more)

  **Advanced (optional): file-based mappings.**

  You can still define mappings as files — author new template JSON under `agent-visualizations-library/` and the agent-specific map under `agent-visualizations-library/agent-visualization-maps/`, then upload them with `scripts/upload_visualization_templates_to_dynamodb.py`. This path is only needed when creating a brand-new template *type*; for mapping existing templates to an agent, use the UI **Generate** option above.
  
  **Example Scenarios**
  
  Pre-configured scenarios help users quickly test agent capabilities:

  ![Example Scenarios](assets/example_scenarios.png)
  
  **User Menu and Settings**
  
  Access tab configuration and other settings through the user menu:

  ![User Menu](assets/user_menu.png)

### 6. Model Configuration

  **Adjust Model Selection:**
  You can change which foundation models are used by each agent in `global_configuration.json`:

  ```json
  {
    "model_inputs": {
      "YourAgentName": {
        "model_id": "global.anthropic.claude-sonnet-5-5",
        "max_tokens": 12000
      }
    }
  }
  ```

### 7. External Agents (A2A)

  **What they are:**
  In addition to the agents that run inside the main AgentCore runtime, the
  repo ships **external agents** — self-contained agents deployed to their own
  AgentCore runtime and reached over the **A2A protocol**. They live in
  [`external-agents/`](external-agents/README.md) and are deployed
  *independently* of `scripts/deploy-ecosystem.sh` so they can run in their own
  runtime (and, if desired, their own account or region) while still being
  invoked as A2A tools by the main agents.

  Two reference agents are included:
  - **AdCreationAgent** — composites brand assets onto standard IAB display ad
    units, uploads them to S3, and returns presigned URLs. Same-account,
    **IAM/SigV4** inbound auth; needs an S3 bucket. Wired into
    `MediaPlanningAgent`.
  - **AAMP Seller Agent** (`--agent AAMPSellerAgent`) — follows the IAB Tech
    Lab seller-agent design (tiered pricing, deal-ID minting, supply-chain
    transparency).
    **Cognito OAuth** inbound auth (no cross-account IAM trust needed), no S3.
    Not wired into any agent by default; add an `external_agent_configs` entry on the agent that should call it.

  **How they connect:**
  Each external agent is referenced by an `external_agent_configs` entry on a
  main agent in `global_configuration.json`. The deployer fills in the deployed
  **runtime ARN** (and, for OAuth, the Cognito pool/client) on that entry.

  **Deploy them:**
  ```bash
  # IAM/SigV4 example (AdCreationAgent)
  python external-agents/deploy_external_agents.py \
      --agent AdCreationAgent \
      --s3-bucket <stack-prefix>-generated-content-<unique-id> \
      --stack-prefix <stack-prefix> --unique-id <unique-id> \
      --region us-east-1 [--profile <aws-profile>]
  ```

  Because the running app reads agent configs from the DynamoDB `AgentConfig`
  table (not the local file), the deployer also patches the live
  `GLOBAL_CONFIG` item so the agent is registered without a full
  re-deploy — pass `--stack-prefix`/`--unique-id` (or `--dynamodb-table`) so it
  can find the table. See [`external-agents/README.md`](external-agents/README.md)
  for inbound-auth details, cross-account notes, and the full flag reference.

  **Note — what is actually tracked in git:** the per-agent source directories
  reached by `deploy_external_agents.py --agent <Name>`
  (`external-agents/AdCreationAgent/`, `external-agents/SellerAgent/`) are
  listed in `.gitignore`, so a clean checkout has the deployer but nothing for
  it to deploy — `--agent <Name>` names a directory you must supply. Two
  reference agents are designed for this mechanism: `AdCreationAgent` and
  `AAMPSellerAgent`, both described above.

  > **AdCP does not use this mechanism.** An earlier `AdCPSellerAgent` was
  > deployed this way; it is gone. The AdCP reference agents live in the tracked
  > [`external-agents/adcp/`](external-agents/adcp/) subtree with their own
  > deploy driver, and are deployed by **Phase 9** rather than by
  > `deploy_external_agents.py`. They are what replaced the removed
  > [AdCP MCP Gateway](#2-external-api-integration) — see
  > [AdCP Reference Agents](#10-adcp-reference-agents-optional).

  > **Don't confuse this with Phase 8.** The `AAMPSellerAgent` described here is
  > a reference **external agent** that lives in this repo under
  > `external-agents/`. It is unrelated to **Phase 8**, which deploys the
  > upstream **IAB Tech Lab AAMP buyer and seller** agents from the IAB repos —
  > see [AAMP Agents](#9-aamp-agents-optional). Both are optional and opt-in,
  > but they are separate features deployed by separate code paths.

  **Deployment is opt-in — external agents (including `AAMPSellerAgent`) do NOT
  deploy automatically.** The main `scripts/deploy-ecosystem.sh` never provisions
  them as part of its standard 11 phases; you deploy them as a separate,
  explicit step. Specifically:
  - **Standard / documented deploy** (`--skip-confirmations true`, or any
    non-interactive run): external agents are **skipped entirely**. The script
    prints the manual `deploy_external_agents.py` command and moves on — the
    AAMP Seller, AdCreation, and AdCP Seller runtimes are **not** created.
  - **Interactive deploy** (running `scripts/deploy-ecosystem.sh` **without**
    `--skip-confirmations`): after the 11 phases complete, the script discovers
    any `external-agents/*/agentcore.json` and asks
    `Deploy external A2A agents now? (y/N)` — the default is **No**. They are
    created only if you explicitly answer `y`.
  - **Manual any time:** run the `deploy_external_agents.py` command shown
    above for the specific `--agent` you want.

  So no code needs to be commented out to avoid creating the AAMP agents under
  the default deployment — they simply won't be created unless you opt in.
  (Deploying them requires Docker with buildx, since external agents build
  ARM64 container images, and provisions additional AgentCore runtimes that
  add to cost.)

### 8. Invocation Notification Hook

  **What it is:**
  A single optional field on any agent's configuration, `notify_on_invocation`,
  that fires a fire-and-forget webhook POST every time that agent is invoked
  with a real user prompt. It is completely independent of the External
  Agents (A2A) feature above — it has no relationship to
  `external_agent_configs`, and the receiving system can be anything (a
  display, a log sink, a workflow trigger), not another agent. It's
  implemented entirely in the Angular frontend; no backend changes are
  involved, and the agent's own behavior and response are never affected by
  whether the notification succeeds, fails, or is even reachable.

  **Configure it:**
  In the Agent Management UI's agent editor, open the **"Invocation
  Notification (optional)"** section and set:
  - **Endpoint URL** — any HTTPS endpoint
  - **Auth Type** — None, IAM (SigV4-signed with your current browser
    session's credentials), or Bearer Token (pasted once, stored as an SSM
    SecureString, sent verbatim as `Authorization: Bearer <token>`)

  **Payload shape:**
  ```json
  {
    "sessionId": "abc123",
    "stepIndex": 0,
    "stepType": "incoming_request",
    "timestamp": "2026-01-01T00:00:00.000Z",
    "content": { "prompt": "...", "session_id": "...", "agent_name": "..." }
  }
  ```
  `stepIndex` increments per conversation session. `stepType` is reserved for
  potential future step types (`thought`, `tool_call`, `tool_result`,
  `response`); only `incoming_request` is emitted today.

  **A note on delivery:** because this is a cross-origin browser POST, the
  receiving endpoint must support CORS (respond to the browser's `OPTIONS`
  preflight) for delivery to succeed when auth is `bearer` or `iam`. The UI
  does not display a "sent"/"delivered" indicator, since a fire-and-forget
  request can't reliably distinguish "delivered" from "silently blocked by
  CORS" — failures are logged to the browser console only.

  **⚠️ A note on cost when scaling connections:** each **Bearer Token** you
  configure — for a notification hook here, or for a static-bearer External
  Agent (A2A) connection — is stored as an AWS Systems Manager Parameter
  Store **SecureString**, and each **A2A OAuth / API-key credential provider**
  stores its secret in **AWS Secrets Manager**. The default deployment uses
  only free standard SSM parameters (reflected as `$0.00` in the cost table
  above), but as you add more authenticated connections these per-item costs
  accrue and are **not** included in the estimate:
  - **Secrets Manager**: ~$0.40 per secret per month, plus ~$0.05 per 10,000
    API calls.
  - **SSM SecureString**: standard-tier parameters have no storage charge, but
    they are KMS-encrypted, so each store/retrieve incurs a small KMS request
    charge; if you exceed the standard-tier parameter limit and switch to the
    advanced tier, that adds ~$0.05 per parameter per month.

  A handful of connections is negligible, but if you wire up many agents with
  bearer-token notifications or many external credential providers, budget for
  these charges and delete parameters/secrets for connections you remove (see
  Cleanup). Prefer IAM (SigV4) auth where possible — it uses the browser
  session's temporary credentials and stores no secret at all.

### 9. AAMP Agents (Optional)

  **What they are:**
  **Phase 8** of `scripts/deploy-ecosystem.sh` deploys the [IAB Tech Lab AAMP](https://iabtechlab.com)
  buyer and seller agents to their own AgentCore runtimes and registers their
  runtime ARNs with the `AAMPBuyerAgent` / `AAMPSellerAgent` entries in this
  stack's agent configuration. The agents come from the upstream IAB repos, which
  the phase clones (or reads locally via `--local-aamp`).

  This is distinct from the `AAMPSellerAgent` reference **external agent** in
  [`external-agents/`](#7-external-agents-a2a) — different code, different
  deploy path.

  **How they run and how the orchestrator uses them:** both agents are **Strands
  A2A** runtimes protected by **OAuth (custom JWT)**; the orchestrator reaches
  the buyer over JSON-RPC `message/stream` (SSE) with a bearer token, and both
  hops retry on cold-start (`424`/`503`). The `MediaPlanningAgent` calls **only the
  buyer** — the buyer plans the campaign and returns real inventory/pricing that
  it sources from the seller internally, so the seller's orchestrator tool entry
  is wired but `enabled: false`. During the long buyer call the UI shows real,
  capped progress milestones (see below); the buyer returns the finished media
  plan as Markdown tables, which the UI can additionally match against the
  agent's visualization templates to render as cards. Full details, including the
  auth/protocol and re-enabling direct seller calls, are in
  [`docs/aamp-deployment-modes.md`](docs/aamp-deployment-modes.md).

  For the sell-side architecture as a whole — this marketplace alongside the
  AdCP buyer/seller/governance agents, their components and interfaces,
  transaction flows, the governance trust model, and the AgentCore runtime and
  deployment architecture — see
  [`docs/agentic-seller-workflow.md`](docs/agentic-seller-workflow.md), with
  operational notes in
  [`docs/agentic-seller-operations.md`](docs/agentic-seller-operations.md).

  **Live progress milestones (the `AgentProgress` table):**
  A campaign plan takes one to two minutes, and A2A gives the caller no way to
  see inside it: a Strands `A2AServer` streams the agent's own answer text as
  status updates, so there is no separate channel the orchestrator could read
  progress from without also duplicating the answer. Instead the two sides share
  a small transactional DynamoDB table:

  | Aspect | Detail |
  | --- | --- |
  | **Table** | `{stack-prefix}-AgentProgress-{unique-id}`, created by `cloudformation/infrastructure-services.yml` (on-demand billing) |
  | **Key schema** | `pk` = `PROGRESS#{a2a-context-id}` (HASH), `sk` = zero-padded sequence number (RANGE), so a Query returns milestones in the order they happened |
  | **Attributes** | `message` (the milestone text shown in the UI), `agent_name` (which agent wrote it), `ts`, `expires_at` |
  | **Lifetime** | Rows self-delete via TTL on `expires_at` (default 1 hour, `AAMP_PROGRESS_TTL_SECONDS`). Nothing here is a source of record, so the table has no point-in-time recovery and is safe to empty at any time |
  | **Correlation key** | The orchestrator mints the A2A `contextId` itself and sends it in the `message/stream` envelope, so both sides agree on the key before the call starts |
  | **IAM** | Buyer runtime role: `dynamodb:PutItem` on this table only (attached by Phase 8 as `AampProgressWrite`). Orchestrator runtime role: `dynamodb:Query`, already covered by its execution-role policy |
  | **Env** | `AAMP_PROGRESS_TABLE` on both runtimes — resolved from the stack output for the buyer (Phase 8) and from the stack naming convention for the orchestrator (Phase 10) |

  Milestones are only written where the work actually happens — the brief is
  parsed, the budget is allocated, the seller is asked for a channel's inventory,
  the seller answers — so a milestone in the chat means that step ran. The
  orchestrator polls the key every few seconds while it waits and forwards each
  new milestone, attributed to the peer agent.

  Both sides degrade quietly. Writes are best-effort and never fail a plan, and
  if the table is missing or unreadable (for example an older stack that has not
  been updated) the orchestrator logs one warning, stops polling, and falls back
  to elapsed-time waiting messages. Interim lines are capped per request so a
  long call cannot flood the transcript.

  > **Upgrading an existing deployment:** the table is created by the
  > `infrastructure-services` stack, so run **Phase 2** before Phases 8 and 9.
  > Until the stack is updated the table does not exist and you get the
  > elapsed-time fallback instead of milestones.

  **It is opt-in.** The phase does nothing unless you ask for it:

  | How you run the script | What Phase 8 does |
  | --- | --- |
  | Interactive (no `--skip-confirmations`) | Prompts `Deploy the AAMP agents now? (y/N)` — default **No** |
  | Non-interactive / `--skip-confirmations` | **Skipped**, printing the command to run it later |
  | `--deploy-aamp` | Deploys without prompting |
  | `--skip-aamp` | Skips without prompting |

  Skipping is safe — no later phase depends on these agents. The rest of the
  deployment, including the UI, works without them; the AAMP agent entries simply
  have no runtime to call.

  **Deploy it on its own** (after a completed deployment):
  ```bash
  ./scripts/deploy-ecosystem.sh \
    --resume-at 8 --deploy-aamp \
    --stack-prefix a4a --unique-id abc123 \
    --region us-east-1 --profile agnts4ad
  ```
  Resuming at 8 also re-runs Phase 10 (AgentCore), Phase 11 (UI config) and Phase 12 (warmup), which is
  what makes the newly deployed AAMP runtimes visible in the UI.

  **Useful flags:**
  | Flag | Purpose |
  | --- | --- |
  | `--deploy-aamp` / `--skip-aamp` | Decide the phase without being prompted |
  | `--local-aamp PATH` | Use local IAB repos (a directory containing `seller-agent/` and `buyer-agent/`) instead of cloning |
  | `--aamp-branch BRANCH` | Branch to clone the IAB repos at (default: `main`) |

  **⚠️ Cost note:** this provisions **two additional AgentCore runtimes** beyond
  the ones in the standard deployment. They are not included in the cost estimate
  in the [Cost](#cost) section above.

### 10. AdCP Reference Agents (Optional)

  **What they are:**
  **Phase 9** deploys a self-contained [AdCP 3.1](https://docs.adcontextprotocol.org) ecosystem from
  the [`external-agents/adcp/`](external-agents/adcp/) subtree. It is the successor to the removed
  AdCP MCP Gateway: instead of flattening AdCP into gateway tool calls, real agents speak the
  protocol to each other.

  Three agents come up, on **four AgentCore runtimes** (the buyer gets two from one codebase):

  | Agent | Runtime | Protocol | What it does |
  |---|---|---|---|
  | Reference **buyer** | `<prefix>_buyer_agent` | HTTP | Serves its own React chat + "journey" UI on CloudFront, and runs the buy journey |
  | Reference **buyer** (A2A) | `<prefix>_buyer_agent_a2a` | A2A (JSON-RPC `message/send`) | The same agent exposed so other agents can call it. **The only AdCP runtime wired into this stack** |
  | Reference **seller** | `<prefix>RefSeller` | MCP | Sandbox seller with fixed fixtures — `get_products`, `create_media_buy`, and the AdCP Media Buy + Accounts surface |
  | Reference **governance** | `<prefix>RefGovernance` | MCP | Mints KMS-signed intent tokens and publishes a JWKS + revocation list from its own CloudFront origin, so a seller can verify a buy was authorized |

  All four use **Cognito `CUSTOM_JWT`** inbound auth against the subtree's **own** user pool — the
  AdCP ecosystem does not share this stack's pool.

  **How they connect to the main agent graph:**
  Only the buyer is wired in. After the driver succeeds, `scripts/wire_adcp_agents.py` writes four
  things:
  - Two **SSM SecureString** parameters holding a `client_credentials` document, at
    `/<PREFIX>/a2a-inbound-tokens/<UID>/AdCPBuyerAgent` and `.../AdCPBuyer`. Two paths for one
    runtime because the reader derives the path from the name it is invoking under.
  - An `external_agent_configs` entry **`AdCPBuyerAgent` on `CampaignAgent`** (and on `MediaPlanningAgent`)
    (`protocol: a2a`, `authType: oauth_m2m`), reached with
    `invoke_specialist(agent_prompt="...", agent_name="AdCPBuyerAgent")`.
  - A top-level `agent_configs` entry **`AdCPBuyer`** — the directly UI-selectable one, carrying the
    same runtime ARN. The two ids must differ: a name that appears in `external_agent_configs` but
    not in `agent_configs` makes the orchestrator build a local stub that fabricates a reply.
  - The live **`GLOBAL_CONFIG`** item in the `AgentConfig` DynamoDB table, which is what the running
    UI actually reads.

  The wiring is a no-op (exit 0) when the buyer's A2A runtime ARN is absent, so a partial AdCP deploy
  cannot leave a config entry pointing at a runtime that does not exist.

  **⚠️ Two follow-ups Phase 9 does not do for you:**
  1. **`AdCPBuyer` will not appear in the UI** until its tab config reaches DynamoDB. The AdCP tab in
     `synthetic_data/configs/tab-configurations.json` already lists it in `availableAgents`, but the
     running UI reads tab config from DynamoDB rather than that file, so you also need
     `python scripts/upload_tab_configs_to_dynamodb.py --force` (the script silently skips without
     `--force`). Reaching the buyer via `CampaignAgent` needs none of this.
  2. **A running `AdFabricAgent` caches `GLOBAL_CONFIG` at cold start.** In a full deployment this is
     harmless, because Phase 10 redeploys the AgentCore agents right after. If you run Phase 9 *on its
     own* against a live stack, the buyer stays unreachable while every config check looks correct —
     either continue through Phase 10, or send one invocation carrying `{"refresh_cache": true}`.

  **It is opt-in:**

  | How you run the script | What Phase 9 does |
  | --- | --- |
  | Interactive (no `--skip-confirmations`) | Prompts `Deploy the AdCP agents now? (y/N)` — default **No** |
  | Non-interactive / `--skip-confirmations` | **Skipped**, printing the command to run it later |
  | `--deploy-adcp` | Deploys without prompting |
  | `--skip-adcp` | Skips without prompting |

  Skipping is safe — no later phase depends on these agents.

  **Deploy it on its own** (after a completed deployment):
  ```bash
  ./scripts/deploy-ecosystem.sh \
    --resume-at 9 --deploy-adcp \
    --stack-prefix a4a --unique-id abc123 \
    --region us-east-1 --profile agnts4ad
  ```
  Resuming at 9 also re-runs Phase 10 (AgentCore), Phase 11 (UI config) and Phase 12 (warmup), which
  is what makes the newly wired buyer visible and refreshes the config cache.

  **Instance prefix.** The AdCP subtree names *every* resource from its own instance prefix, so
  Phase 9 derives one as `<STACK_PREFIX><UNIQUE_ID>`, lowercased, reduced to `[a-z0-9]` and truncated
  to 20 characters, then passes it explicitly as `deploy_all.py --prefix`. Including the unique id is
  what keeps two stacks in one account apart. Passing it explicitly is also load-bearing: without it
  the subtree falls back to whatever its local `deployments.local.json` holds, which once caused a
  deploy to update *another* project's runtimes because every derived name matched.

  **Driving the subtree directly.** Phase 9 runs the subtree's own driver whole rather than
  reimplementing it. You can run it yourself, including one step at a time:
  ```bash
  cd external-agents/adcp
  python3 deploy_all.py --dry-run                # print the plan, change nothing
  python3 deploy_all.py --prefix a4aabc123       # full run against one instance
  python3 deploy_all.py --only deploy-ref-seller # or --only 5; steps take names or numbers
  ```
  The step numbers are the subtree's own and are unrelated to this repo's phase numbers. See
  [`external-agents/adcp/README.md`](external-agents/adcp/README.md) for the full step table, the
  cost breakdown, and how account-scoped values are derived rather than committed.

  **Prerequisites Phase 9 does not preflight:** the subtree needs `uv`, the `agentcore` CLI on
  `PATH`, Docker (it builds container images), and Node.js with the CDK for the governance agent's
  stack. It creates its own Python virtual environments in its first step.

  **Sellers referenced but not included.** `deploy_all.py` carries inactive, commented-out steps for
  `poseidon-seller`, `gotham-seller`, a reach service and a retired `triton-seller`. Those are not
  part of this repository — only the reference buyer, seller and governance agents are. The
  semantic-cache steps (`cache-buckets`, `publish-cache`, `corpus`) are disabled for the same reason,
  since they served only those sellers.

  **⚠️ Cost and cleanup.** This provisions four AgentCore runtimes, three DynamoDB tables, three S3
  buckets, two CloudFront distributions, a KMS asymmetric signing key, a Secrets Manager secret and a
  separate Cognito user pool. Standing cost is roughly **$2.45/month** (see [Cost](#cost)).
  `./scripts/deploy-ecosystem.sh --cleanup` removes it as its first step, and
  `./scripts/deploy-ecosystem.sh --cleanup-adcp` removes just these agents while leaving the rest of
  the stack running. See [Cleanup](#cleanup).

### 11. Quick MCP Gateway (Optional)

  **Phase 13** of `scripts/deploy-ecosystem.sh` puts an Amazon Bedrock AgentCore MCP Gateway in
  front of the agents so **Amazon Quick Suite** (web and desktop), **Kiro** and **Claude
  Desktop** can call them as MCP tools — no AWS CLI needed for business users.

  Four tools are exposed: `list_agents`, `get_agent_schema`, `invoke_agent` and
  `get_agent_conversation`.

  The phase is **optional and opt-in**:

  | How you run the script | What Phase 13 does |
  | --- | --- |
  | Interactive, no flag | Asks you |
  | `--deploy-quick-gateway` | Deploys without prompting |
  | `--skip-quick-gateway` | Skips without prompting |
  | `--non-interactive` or `--skip-confirmations` | Skips |

  ```bash
  # Deploy just the gateway against an existing stack
  scripts/deploy-ecosystem.sh \
    --resume-at 13 --deploy-quick-gateway \
    --stack-prefix <PREFIX> --unique-id <UID> --region <REGION> --profile <PROFILE>
  ```

  **What it creates:** a Cognito resource server and app client on the user pool your stack
  already has, an MCP Gateway with a Cognito JWT authorizer, and an IAM role that lets the
  gateway invoke one Lambda. The app client secret is stored in SSM as a `SecureString` at
  `/<PREFIX>/quick-gateway/<UID>/client-secret` and is never printed to the deploy log.

  **Skipping is safe.** The `a4a-mcp-handler` Lambda behind the gateway is created in Phase 2
  with every stack, but without Phase 13 it has no gateway in front of it and an empty
  `GUIDANCE_RUNTIME_ARN`, so nothing invokes it.

  **Skills:** ready-made Amazon Quick Suite skill definitions live in
  [`quick-skill/`](quick-skill/). Upload them through the Quick UI to get guided demo flows.

  Full setup instructions for all four access methods, including a manual path that does not
  use the deployment script: **[docs/QUICK_SETUP_GUIDE.md](docs/QUICK_SETUP_GUIDE.md)**

### 12. Enabling SSO (Optional)

  The UI signs users in with a Cognito email and password by default. It can also offer
  **sign-in with SSO** through any OIDC identity provider: Okta, Microsoft Entra ID, Ping, or
  your own.

  The core stack sets SSO up from deploy flags. It registers the identity provider in the user
  pool, adds a hosted UI domain (or uses the one the pool already has, such as the Quick MCP
  Gateway's), and lists the provider and the site URLs on the app client. The UI configuration
  (Phase 11) reads the result from the stack, so the login page shows the SSO button only while
  SSO is on. The browser uses the authorization code flow with PKCE and state, and the client
  secret stays in Secrets Manager, read only by CloudFormation.

  After the core stack (Phase 2), and in the final summary, every deploy prints what the identity
  provider needs: the user pool ID, the hosted UI domain and the redirect URI. Register a client
  in the provider with that redirect URI, store its client secret in Secrets Manager, then turn
  SSO on for the deployed stack:

  ```bash
  ./scripts/deploy-ecosystem.sh --sso-only \
    --stack-prefix <PREFIX> --region <REGION> --profile <PROFILE> \
    --sso-provider <IDP_NAME> \
    --sso-issuer <ISSUER_URL> \
    --sso-client-id <CLIENT_ID> \
    --sso-client-secret-name <SECRET_NAME>
  ```

  `--sso-only` updates only the core stack, then rebuilds and uploads the UI. Later deploys keep
  the SSO settings without the flags, and `--sso-only --disable-sso` turns SSO off.

  | Flag | Environment variable | Default | Purpose |
  | --- | --- | --- | --- |
  | `--sso-provider NAME` | `SSO_PROVIDER` | none | Name to register the identity provider under; the SSO button sends it |
  | `--sso-issuer URL` | `SSO_ISSUER_URL` | none | The provider's OIDC issuer URL |
  | `--sso-client-id ID` | `SSO_CLIENT_ID` | none | Client ID registered in the provider |
  | `--sso-client-secret-name NAME` | `SSO_CLIENT_SECRET_NAME` | none | Secrets Manager secret (name or ARN) holding the client secret as a plain string |
  | `--sso-scopes SCOPES` | `SSO_SCOPES` | `openid email profile` | Scopes requested from the provider |
  | `--sso-label LABEL` | `SSO_LABEL` | `Sign in with SSO` | Text of the SSO button |
  | `--disable-sso` | `SSO_DISABLE=true` | off | Removes the identity provider and the button |
  | `--sso-only` | `SSO_ONLY=true` | off | Updates only the core stack, then rebuilds and uploads the UI |

  SSO turns on when the provider, issuer, client ID and secret name are given together; the
  deploy stops when only some of them are given, or when the secret does not exist. Every SSO
  user gets the same browser role as the demo user (`AuthenticatedRole`), so the provider's
  access policy decides who can sign in.

  Step by step, with verification and troubleshooting: **[docs/SSO_SETUP_GUIDE.md](docs/SSO_SETUP_GUIDE.md)**

## Next Steps 

**Enhance and customize your Agentic Application:**

### 1. Customize Agent Behavior

**Modify Agent Instructions:**
- Edit agent configurations via the Agent Management UI, or edit files in `agentcore/deployment/agent/agent-instructions-library/` and upload to DynamoDB
- Update agent-specific configuration and collaboration configurations via the UI or in `agentcore/deployment/agent/global_configuration.json` (seed file)

**Add Custom Knowledge:**
- Upload your own data to the synthetic_data directories
- Modify knowledge base configurations in `cloudformation/generic-configs/knowledgebases/`
- Redeploy knowledge bases with new data sources

### 2. Extend Agent Capabilities

**Add New Specialist Agents:**
- Create new agent configurations following existing patterns
- Define new collaboration relationships with orchestrator agents
- Implement custom business logic and response templates

**Integrate External APIs:**
- Add new external API integrations to AgentCore containers
- Implement custom data sources for real-time information
- Configure API authentication and rate limiting

### 3. Production Readiness

**Security Enhancements:**
- Implement fine-grained IAM policies for production use
- Configure VPC endpoints for private network access
- Set up AWS WAF for web application protection
- Enable CloudTrail for audit logging

**Cost Optimization:**
- Implement usage-based scaling policies
- Configure model selection based on cost/performance requirements
- Set up cost allocation tags for detailed billing analysis
- Monitor and optimize knowledge base query patterns

### 4. Integration with Existing Systems

**The other AWS advertising guidances:**
- **[Embedding a Direct Deals Manager in Prebid on AWS](#mcp-tool-server-connectivity)** — its MCP control plane turns an agent's media plan into live, biddable direct-sold demand, which the `artfhouse` bid adapter offers into the publisher's Prebid auction. `CampaignActivationAgent` ships for it; the endpoint and credentials are yours to supply
- **[Accelerator-Optimized Agentic Bidding on AWS](https://github.com/aws-solutions-library-samples/guidance-for-accelerator-optimized-agentic-bidding-on-aws)** (ARTF) — no direct relationship. Its Prebid variant (`--with-prebid`) hosts the auction and runs the `artfhouse` bid adapter and `artfhouse-demand` service that bid those campaigns
- What each one requires, what it exposes, and what has to happen on which side: [`composability-documentation/integrations.md`](composability-documentation/integrations.md)

**CRM Integration:**
- Connect agents to Salesforce, HubSpot, or other CRM systems via MCP, A2A, or API
- Implement customer data synchronization
- Add lead scoring and opportunity management capabilities

**Analytics Platform Integration:**
- Connect to Google Analytics, Adobe Analytics, or similar platforms
- Implement real-time performance data feeds
- Add custom attribution modeling capabilities

**Marketing Automation:**
- Integrate with marketing automation platforms
- Implement campaign execution workflows
- Add automated optimization triggers

### 5. Advanced Features

**Multi-Tenant Architecture:**
- Implement customer-specific agent configurations
- Add data isolation and security boundaries
- Configure customer-specific knowledge bases

**Real-Time Optimization:**
- Implement streaming data integration
- Add real-time bidding simulation capabilities
- Configure automated optimization triggers

**Advanced Analytics:**
- Implement custom machine learning models
- Add predictive analytics capabilities
- Configure advanced attribution modeling

### 6. Development and Testing

**Local Development:**
```bash
# Set up local development environment
cd bedrock-adtech-demo
npm install
npm run start
```
**Automated Testing:**
- Implement agent response validation
- Set up automated regression testing
- Configure performance benchmarking

**Continuous Deployment:**
- Set up CI/CD pipelines for agent updates
- Implement blue-green deployment strategies
- Configure automated rollback capabilities


## Cleanup 

**Remove all application resources using the automated cleanup:**

### 1. Automated Cleanup (Recommended)

The deployment script includes comprehensive cleanup functionality:

```bash
# Complete cleanup of all resources
./scripts/deploy-ecosystem.sh --cleanup

# Cleanup with stack-specific parameters
./scripts/deploy-ecosystem.sh \
  --cleanup \
  --stack-prefix a4a \
  --region us-east-1 \
  --profile agnts4ad \ 
  --unique-id 12sek1
```

The automated cleanup removes:
- **AdCP reference agents (Phase 9)**, if deployed — see the note below
- **AgentCore containers and runtimes**
- **Legacy AdCP MCP Gateway resources** — the gateway was [removed](#adcp-migration-status) and is no longer
  created, so these exist only on stacks deployed before the removal. Cleanup still deletes them so they stop
  billing:
  - MCP Gateway and all associated gateway targets
  - Lambda function (`{stack-prefix}-adcp-handler-{unique-id}`)
  - IAM role (`{stack-prefix}-adcp-lambda-role-{unique-id}`)
  - SSM parameters for gateway configuration
- **All CloudFormation stacks**
- **S3 buckets and contents**
- **ECR repositories and images**
- **Knowledge base and data sources**
- **Cognito user pools**
- **CloudFront distributions**

**Note:** The cleanup script queries AWS directly to find resources matching your stack prefix, so it works even if local tracking files are missing.

> ### Cleaning up the AdCP agents (Phase 9)
>
> The AdCP subtree names everything from its own instance prefix, `<STACK_PREFIX><UNIQUE_ID>`
> lowercased and stripped to `[a-z0-9]` (so `a4a` + `abc123` becomes `a4aabc123`), not from
> `<STACK_PREFIX>-*`. `--cleanup` derives that prefix the same way Phase 9 did and runs
> `scripts/cleanup_adcp_agents.py` against it as its first step, before the AgentCore cleanup. It
> prints an inventory, asks once to confirm, and then asks separately about the KMS signing key.
>
> To remove only the AdCP agents and keep the rest of the stack running:
>
> ```bash
> ./scripts/deploy-ecosystem.sh --cleanup-adcp --stack-prefix a4a --unique-id 12sek1 --region us-east-1
> ```
>
> For an instance orphaned by an older `--cleanup` (or one whose `.unique-id` file is gone), run the
> script directly with the prefix from `external-agents/adcp/deployments.local.json`:
>
> ```bash
> .venv-deployment/bin/python scripts/cleanup_adcp_agents.py --prefix a4aabc123 --region us-east-1 --dry-run
> .venv-deployment/bin/python scripts/cleanup_adcp_agents.py --prefix a4aabc123 --region us-east-1 \
>   --stack-prefix a4a --unique-id abc123 --manifest external-agents/adcp/deployments.local.json
> ```
>
> With `ADCP=<that prefix>`, it removes:
>
> | Resource | Name |
> |---|---|
> | CloudFormation stacks | `AgentCore-${ADCP}RefSeller-default`, `AgentCore-${ADCP}RefGovernance-default` (these own the seller and governance runtimes, their ECR repos, CodeBuild projects, Lambdas and roles) |
> | AgentCore | runtimes `${ADCP}_buyer_agent`, `${ADCP}_buyer_agent_a2a`; OAuth2 credential provider `${ADCP}-agents-m2m` |
> | ECR / CodeBuild | the buyer runtimes' repositories and build projects |
> | DynamoDB tables | `${ADCP}-reference-seller-state`, `${ADCP}-reference-governance-state`, `${ADCP}-buyer-agent-sessions` |
> | S3 buckets | `${ADCP}-buyer-agent-sessions`, `${ADCP}-buyer-agent-ui`, `${ADCP}-reference-governance` |
> | CloudFront | the buyer UI and governance origin distributions and their origin access controls |
> | Cognito | user pool `${ADCP}-buyer-agent-users` with its hosted domain and clients; identity pool `${ADCP}_buyer_agent_ui` |
> | IAM | `${ADCP}-buyer-agent-agentcore-execution`, `${ADCP}-buyer-agent-ui-reader` |
> | Secrets Manager | `adcp/cognito/${ADCP}-agents-m2m` |
> | SSM | `/<STACK_PREFIX>/a2a-inbound-tokens/<UNIQUE_ID>/AdCPBuyerAgent` and `.../AdCPBuyer` (these follow the main stack prefix) |
> | CloudWatch Logs | the runtime, CodeBuild and Lambda log groups |
> | Local | the instance entry in `deployments.local.json`; the `AdCPBuyer` and `AdCPBuyerAgent` entries in `global_configuration.json` and the live `AgentConfig` table, when they point at this instance |
> | KMS | `alias/${ADCP}-governance-signing`, **only when you answer yes to the separate prompt** (or pass `--delete-kms-key` to the script). It costs $1.00/month while retained |
>
> Scheduling the KMS key for deletion is irreversible after its 7-day window, and the governance
> runtime will not start without a resolvable key, which is why it gets its own decision.

### 2. Verify Cleanup

**Check remaining resources:**
```bash
# Check CloudFormation stacks
aws cloudformation list-stacks \
  --stack-status-filter CREATE_COMPLETE UPDATE_COMPLETE \
  --region us-east-1 \
  --profile agnts4ad \
  --query 'StackSummaries[?contains(StackName, `a4a`)].StackName'

# Check S3 buckets
aws s3 ls --profile agnts4ad | grep a4a

# Check ECR repositories
aws ecr describe-repositories --region us-east-1 --profile agnts4ad | grep agentcore

# Check agent runtimes
aws bedrock-agentcore-control list-agent-runtimes --region us-east-1 --profile agnts4ad

# Check MCP Gateways
aws bedrock-agentcore-control list-gateways \
  --region us-east-1 \
  --profile agnts4ad \
  --query 'items[?contains(name, `a4a`)]'

# Check AdCP Lambda functions
aws lambda list-functions \
  --region us-east-1 \
  --profile agnts4ad \
  --query 'Functions[?contains(FunctionName, `adcp-handler`)]'

# Check knowledge bases (separate Bedrock service)
aws bedrock-agent list-knowledge-bases --region us-east-1 --profile agnts4ad
```

**Expected cleanup result:**
```
✓ CloudFormation stacks: All deleted
✓ S3 buckets: All removed
✓ ECR repositories: All deleted
✓ AgentCore agents: All removed
✓ MCP Gateways: All deleted
✓ AdCP Lambda functions: All removed
✓ Knowledge base: Deleted
```

### 3. Manual Gateway Cleanup (if needed)

The AdCP MCP Gateway was [removed](#adcp-migration-status), so no current deployment has these resources.
Use this only for a stack created before the removal, if the automated cleanup did not reach it:

```bash
# 1. List gateways to find the gateway ID
aws bedrock-agentcore-control list-gateways \
  --region us-east-1 \
  --profile agnts4ad

# 2. List and delete gateway targets first
GATEWAY_ID="a4a-ads-gw-abc123-xxxxxxxxxx"
aws bedrock-agentcore-control list-gateway-targets \
  --gateway-identifier $GATEWAY_ID \
  --region us-east-1 \
  --profile agnts4ad

# Delete each target
aws bedrock-agentcore-control delete-gateway-target \
  --gateway-identifier $GATEWAY_ID \
  --target-id <target-id> \
  --region us-east-1 \
  --profile agnts4ad

# 3. Delete the gateway
aws bedrock-agentcore-control delete-gateway \
  --gateway-identifier $GATEWAY_ID \
  --region us-east-1 \
  --profile agnts4ad

# 4. Delete the Lambda function
aws lambda delete-function \
  --function-name a4a-adcp-handler-abc123 \
  --region us-east-1 \
  --profile agnts4ad

# 5. Delete the IAM role (detach policies first)
ROLE_NAME="a4a-adcp-lambda-role-abc123"
aws iam detach-role-policy \
  --role-name $ROLE_NAME \
  --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole
aws iam delete-role --role-name $ROLE_NAME

# 6. Delete SSM parameter
aws ssm delete-parameter \
  --name "/a4a/adcp_gateway/abc123" \
  --region us-east-1 \
  --profile agnts4ad
```

**Note:** Some resources like CloudWatch logs may have retention policies and won't be immediately deleted. These will be automatically cleaned up based on their retention settings.

## FAQ, known issues, additional considerations, and limitations 

### Known Issues

**Issue: AWS CLI version compatibility**
- **Symptom**: `aws: error: argument command: Invalid choice, valid choices are:` when using `bedrock-agentcore-control` commands
- **Resolution**: Update AWS CLI to version 2.32+ which includes AgentCore support
- **Command**: 
  - macOS: `curl "https://awscli.amazonaws.com/AWSCLIV2.pkg" -o "AWSCLIV2.pkg" && sudo installer -pkg AWSCLIV2.pkg -target /`
  - Linux: `curl "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o "awscliv2.zip" && unzip awscliv2.zip && sudo ./aws/install --update`

**Issue: Stack in ROLLBACK_COMPLETE state**
- **Symptom**: CloudFormation stack deployment fails and enters ROLLBACK_COMPLETE state
- **Resolution**: The deployment script automatically detects and handles this by deleting the failed stack and recreating it
- **Manual fix**: `aws cloudformation delete-stack --stack-name <stack-name> --region <region>`

**Issue: AgentCore container build failures**
- **Symptom**: Docker build fails during AgentCore deployment
- **Resolution**: Ensure Docker is installed and running, check ECR permissions. Resume deploy script at step 10.
- **Command**: `docker --version` and verify ECR push permissions

**Issue: Knowledge base creation failures**
- **Symptom**: Knowledge bases fail to create or remain in CREATING state
- **Resolution**: Check S3 bucket permissions and OpenSearch Serverless configuration
- **Debug**: Check CloudWatch logs for bedrock-agentcore service

**Issue: AdCP Gateway target creation fails with AccessDeniedException**
- **Symptom**: Gateway is created but target creation fails with "User is not authorized to perform: bedrock-agentcore:CreateGatewayTarget"
- **Resolution**: Your IAM role needs `bedrock-agentcore:CreateGatewayTarget` permission. The deployment script handles this gracefully and will retry on subsequent runs once the gateway is in READY state.
- **Manual fix**: Add the permission to your IAM policy or wait for the gateway to be READY and re-run the deployment script

**Issue: UI not loading or showing errors**
- **Symptom**: CloudFront URL returns errors or blank page
- **Resolution**: Check S3 bucket policy, CloudFront distribution status
- **Debug**: Check browser developer console for specific errors

### Additional Considerations

**Performance Considerations:**
- **Cold Start**: First agent invocation may take 30-60 seconds for container initialization
- **Concurrent Requests**: AgentCore containers handle multiple concurrent requests efficiently
- **Memory Usage**: Shared memory system maintains context across agent interactions within sessions
- **Model Selection**: Orchestrator and specialist agents use Claude Sonnet 5.5 by default, with the option to switch specialists to Claude Haiku 5.5 for cost optimization

**Security Considerations:**
- **IAM Roles**: Each agent has specific IAM permissions for required AWS services only
- **Network Security**: AgentCore containers run in managed AWS environment with built-in security
- **Data Privacy**: All synthetic data uses fictional company names and anonymized metrics
- **Authentication**: Cognito provides secure user authentication for the demo interface

**Cost Optimization:**
- **Pay-per-use**: AgentCore containers only incur costs when processing requests
- **Model Selection**: Intelligent model assignment based on task complexity reduces costs
- **Resource Cleanup**: Use the cleanup script to avoid ongoing charges when not in use
- **Monitoring**: Set up CloudWatch alarms to monitor usage and costs

### Limitations

**Regional Limitations:**
- **AgentCore Availability**: Not available in all AWS regions - check current regional support
- **Model Availability**: Foundation model availability varies by region
- **Feature Parity**: Some features may not be available in all regions

**Technical Limitations:**
- **Container Concurrency**: Default limit of 10 concurrent AgentCore containers per region
- **Session Memory**: Shared memory is session-based and doesn't persist across different sessions
- **External API Dependencies**: Weather and social media integrations depend on external service availability
- **MCP Tool Server Connectivity**: The MCP client is wired and supports OAuth 2.0 `client_credentials`, but no `mcp_servers` entry ships with a populated endpoint or credential, and no deployment phase provisions one. `CampaignActivationAgent` ships with its tool server disabled for this reason. Connecting one — endpoint, SSM credential document, caller wiring, UI tab — is a manual step: see [MCP tool servers](#mcp-tool-server-connectivity) and [`composability-documentation/integrations.md`](composability-documentation/integrations.md)
- **File Upload Limits**: Knowledge base file uploads limited by S3 and OpenSearch constraints

**Functional Limitations:**
- **Demo Data**: Uses synthetic advertising data - not suitable for production decision-making
- **Model Responses**: AI-generated responses are for demonstration purposes only
- **Real-time Data**: External API integrations provide sample data, not production-grade real-time feeds
- **Scalability**: Designed for demonstration - production use requires additional optimization

For any feedback, questions, or suggestions, please use the issues tab under this repo.

## Notices 

*Customers are responsible for making their own independent assessment of the information in this Guidance. This Guidance: (a) is for informational purposes only, (b) represents AWS current product offerings and practices, which are subject to change without notice, and (c) does not create any commitments or assurances from AWS and its affiliates, suppliers or licensors. AWS products or services are provided "as is" without warranties, representations, or conditions of any kind, whether express or implied. AWS responsibilities and liabilities to its customers are controlled by AWS agreements, and this Guidance is not part of, nor does it modify, any agreement between AWS and its customers.*

## Authors 

- Zelle Steyn
- Ranjith Krishnamoorthy
- Negin Rouhanizadeh
