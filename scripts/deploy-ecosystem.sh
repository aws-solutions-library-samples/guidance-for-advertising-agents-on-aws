#!/bin/bash

# Agentic Advertising Ecosystem (ID SO9631) - Complete Deployment Script (AgentCore-focused)
# This script deploys the complete agent ecosystem using AgentCore agents exclusively
#
# DEPLOYMENT METHOD:
# - Default: AgentCore Starter Toolkit (CodeBuild-based, no Docker required)
# - Optional: Docker-based deployment via build_and_deploy.sh (set DEPLOY_METHOD=docker)
#
# NON-INTERACTIVE MODE:
# - Deploys AgentCore agents by default
# - Set INTERACTIVE_MODE=false to skip prompts
#
# USAGE EXAMPLES:
# Interactive deployment (toolkit, no Docker):
#   ./scripts/deploy-ecosystem.sh
#
# Non-interactive deployment (all agents):
#   INTERACTIVE_MODE=false ./scripts/deploy-ecosystem.sh
#
# Force Docker-based deployment:
#   DEPLOY_METHOD=docker ./scripts/deploy-ecosystem.sh
#
# Deploy with specific stack prefix:
#   ./scripts/deploy-ecosystem.sh --stack-prefix mystack

set -e

# Set project root directory (parent of scripts directory)  
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# AAMP Phase 8 (optional; IAB buyer & seller) deploy function lives in its own
# file to keep this script manageable. It defines deploy_aamp_agents() which
# relies on helpers/vars defined below (print_*, aws_cmd, PYTHON_CMD, etc.) at
# call time. The phase is opt-in — see prompt_and_deploy_aamp_agents().
source "${SCRIPT_DIR}/deploy_aamp_agents.sh"

# Ensure we're working from the project root directory
cd "$PROJECT_ROOT" || {
    echo "Error: Could not change to project root directory: $PROJECT_ROOT"
    exit 1
}

# Configuration defaults
STACK_PREFIX="${STACK_PREFIX:-sim}"
AWS_REGION="${AWS_REGION:-us-east-1}"
# Empty means "use whatever the AWS SDK/CLI resolves on its own" (env vars, an
# instance role, an active SSO session). main() decides whether to fall back to
# the "default" profile — see the resolution there. The one hard rule: an empty
# AWS_PROFILE must never be *exported*, because boto3 and the CLI then look for a
# profile literally named "" and fail with
# "ProfileNotFound: The config profile () could not be found".
AWS_PROFILE="${AWS_PROFILE:-}"
DEMO_USER_EMAIL="${DEMO_USER_EMAIL:-}"
IMAGE_GENERATION_MODEL="${IMAGE_GENERATION_MODEL:-amazon.nova-canvas-v1:0}"
INTERACTIVE_MODE="${INTERACTIVE_MODE:-true}"
SKIP_CONFIRMATIONS="${SKIP_CONFIRMATIONS:-false}"
RESUME_AT_STEP=1
UNIQUE_ID="${UNIQUE_ID:-}"
CLEAN_DEPLOYMENT=true
# AAMP (Phase 8, optional) deploy inputs — see scripts/deploy_aamp_agents.sh
LOCAL_AAMP_PATH="${LOCAL_AAMP_PATH:-}"
AAMP_BRANCH="${AAMP_BRANCH:-main}"
# Whether to run the optional AAMP phase. "true"/"false" decide outright;
# empty means ask in interactive mode and skip otherwise.
DEPLOY_AAMP="${DEPLOY_AAMP:-}"
# Whether to run the optional AdCP phase (Phase 9). Same tri-state as DEPLOY_AAMP.
DEPLOY_ADCP="${DEPLOY_ADCP:-}"
# Whether to run the optional Quick MCP Gateway phase (Phase 13). Same tri-state as
# DEPLOY_AAMP: "true"/"false" decide outright; empty means ask in interactive mode and
# skip otherwise.
DEPLOY_QUICK_GATEWAY="${DEPLOY_QUICK_GATEWAY:-}"
# Sign-in with SSO through an OIDC identity provider that the core stack registers in the
# Cognito user pool. Giving all four of SSO_PROVIDER, SSO_ISSUER_URL, SSO_CLIENT_ID and
# SSO_CLIENT_SECRET_NAME turns SSO on. Later runs without them keep the stack's SSO
# settings, and SSO_DISABLE=true turns SSO off. See docs/SSO_SETUP_GUIDE.md.
SSO_PROVIDER="${SSO_PROVIDER:-}"
SSO_ISSUER_URL="${SSO_ISSUER_URL:-}"
SSO_CLIENT_ID="${SSO_CLIENT_ID:-}"
# Name or ARN of a Secrets Manager secret that holds the client secret as a plain string.
# Only CloudFormation reads the value; this script checks that the secret exists.
SSO_CLIENT_SECRET_NAME="${SSO_CLIENT_SECRET_NAME:-}"
# Empty scopes or label mean "not given": a run that keeps SSO keeps the stack's value,
# and a run that turns SSO on uses the default.
SSO_SCOPES="${SSO_SCOPES:-}"
SSO_LABEL="${SSO_LABEL:-}"
SSO_DEFAULT_SCOPES="openid email profile"
SSO_DEFAULT_LABEL="Sign in with SSO"
SSO_DISABLE="${SSO_DISABLE:-false}"
# true: update only the core stack's SSO settings, then rebuild and upload the UI.
SSO_ONLY="${SSO_ONLY:-false}"
# Set by prepare_sso_parameters: the core stack's SSO parameters, already quoted for the
# eval in deploy_stack, and what the run does with SSO (on, off, keep or none).
SSO_STACK_PARAMETERS=""
SSO_MODE="none"
CLEANUP_MODE=false
# --cleanup-adcp: remove only the optional AdCP reference agents (Phase 9), leaving the rest of the
# stack in place.
CLEANUP_ADCP_MODE=false

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Function to print colored output
print_status() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

print_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

print_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

print_step() {
    echo -e "${BLUE}[STEP]${NC} $1"
}

print_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $1"
}

# Python environment setup
PYTHON_CMD="python3"
VENV_PATH="${PROJECT_ROOT}/.venv-deployment"

# AgentCore Starter Toolkit is pinned and installed INTO the deployment venv so
# the `agentcore` CLI used here is a known-good version, independent of whatever
# (possibly old) global `agentcore` happens to be on PATH. Override the pin with
# AGENTCORE_TOOLKIT_VERSION=x.y.z if needed.
AGENTCORE_TOOLKIT_VERSION="${AGENTCORE_TOOLKIT_VERSION:-0.3.9}"
AGENTCORE_BIN="${VENV_PATH}/bin/agentcore"
# The deploy subcommand was renamed launch -> deploy in newer toolkit versions;
# detected at setup time against the pinned binary.
AGENTCORE_DEPLOY_SUBCMD="deploy"

# Python version for the deployment venv. The starter toolkit renders the
# runtime Dockerfile as FROM uv:python<venv version>-bookworm-slim, so this also
# sets the Python version the deployed AgentCore runtime runs on.
DEPLOY_PYTHON_VERSION="${DEPLOY_PYTHON_VERSION:-3.12}"

# Print the major.minor version of a Python interpreter, or nothing.
python_minor_version() {
    "$1" -c 'import sys; print(f"{sys.version_info[0]}.{sys.version_info[1]}")' 2>/dev/null
}

# Create $VENV_PATH on $DEPLOY_PYTHON_VERSION. Tries pythonX.Y, then uv (which
# downloads the interpreter if missing). Returns 1 if neither works.
create_versioned_venv() {
    local py="python${DEPLOY_PYTHON_VERSION}"
    if command -v "$py" >/dev/null 2>&1 && "$py" -m venv "$VENV_PATH" 2>/dev/null; then
        print_status "Created venv with $(command -v "$py")"
        return 0
    fi
    rm -rf "$VENV_PATH"
    if command -v uv >/dev/null 2>&1 && uv venv --seed --python "$DEPLOY_PYTHON_VERSION" "$VENV_PATH" >/dev/null 2>&1; then
        print_status "Created venv with uv (Python ${DEPLOY_PYTHON_VERSION})"
        return 0
    fi
    rm -rf "$VENV_PATH"
    return 1
}

# Function to setup Python environment with required dependencies
setup_python_environment() {
    print_status "Setting up Python environment for AWS operations..."

    # A reused venv keeps the Python it was built with, so rebuild one on the
    # wrong version. Only rebuild if the target version is actually obtainable,
    # otherwise the rebuild would land on the same fallback interpreter.
    if [ -x "$VENV_PATH/bin/python" ]; then
        local venv_version
        venv_version=$(python_minor_version "$VENV_PATH/bin/python" || true)
        if [ "$venv_version" != "$DEPLOY_PYTHON_VERSION" ]; then
            if command -v "python${DEPLOY_PYTHON_VERSION}" >/dev/null 2>&1 || command -v uv >/dev/null 2>&1; then
                print_warning "Deployment venv is Python ${venv_version:-unknown}, expected ${DEPLOY_PYTHON_VERSION}; rebuilding it"
                rm -rf "$VENV_PATH"
            else
                print_warning "Deployment venv is Python ${venv_version:-unknown}, expected ${DEPLOY_PYTHON_VERSION}, and neither python${DEPLOY_PYTHON_VERSION} nor uv is installed; keeping it"
            fi
        fi
    fi

    if [ ! -d "$VENV_PATH" ]; then
        print_status "Creating Python ${DEPLOY_PYTHON_VERSION} virtual environment..."
        if ! create_versioned_venv; then
            local fallback_version
            fallback_version=$(python_minor_version python3 || true)
            print_warning "Neither python${DEPLOY_PYTHON_VERSION} nor uv could create the venv; falling back to system python3 (${fallback_version:-unknown})."
            print_warning "The AgentCore runtime will be built on Python ${fallback_version:-unknown}. Install uv or python${DEPLOY_PYTHON_VERSION} to avoid this."
            python3 -m venv "$VENV_PATH"
            if [ $? -ne 0 ]; then
                print_error "Failed to create virtual environment. Please ensure python3-venv is installed."
                print_error "On Ubuntu/Debian: sudo apt-get install python3-venv"
                print_error "On macOS: python3 should include venv by default"
                exit 1
            fi
        fi
    fi
    
    # Activate virtual environment and set Python command
    source "$VENV_PATH/bin/activate"
    PYTHON_CMD="$VENV_PATH/bin/python"
    
    # Check if boto3 is installed
    if ! $PYTHON_CMD -c "import boto3" 2>/dev/null; then
        print_status "Installing required Python dependencies (boto3, botocore)..."
        $PYTHON_CMD -m pip install --upgrade pip
        $PYTHON_CMD -m pip install boto3 botocore
        
        if [ $? -ne 0 ]; then
            print_error "Failed to install Python dependencies"
            exit 1
        fi
        
        print_success "✅ Python dependencies installed successfully"
    else
        print_status "✅ Python dependencies already available"
    fi

    # Install the AgentCore Starter Toolkit (pinned) INTO the venv. The user's
    # global `agentcore` may be an older toolkit that lacks `--deployment-type`,
    # which breaks `agentcore configure`. Installing a pinned version here and
    # invoking it via $AGENTCORE_BIN makes deployment deterministic.
    local installed_toolkit_version=""
    installed_toolkit_version=$("$AGENTCORE_BIN" --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || echo "")
    if [ "$installed_toolkit_version" != "$AGENTCORE_TOOLKIT_VERSION" ]; then
        print_status "Installing AgentCore Starter Toolkit ${AGENTCORE_TOOLKIT_VERSION} into deployment venv..."
        $PYTHON_CMD -m pip install --upgrade "bedrock-agentcore-starter-toolkit==${AGENTCORE_TOOLKIT_VERSION}"
        if [ $? -ne 0 ]; then
            print_error "Failed to install bedrock-agentcore-starter-toolkit==${AGENTCORE_TOOLKIT_VERSION} into the deployment venv"
            exit 1
        fi
        print_success "✅ AgentCore Starter Toolkit ${AGENTCORE_TOOLKIT_VERSION} installed in venv"
    else
        print_status "✅ AgentCore Starter Toolkit ${AGENTCORE_TOOLKIT_VERSION} already present in venv"
    fi

    if [ ! -x "$AGENTCORE_BIN" ]; then
        print_error "agentcore CLI not found in venv at: $AGENTCORE_BIN"
        exit 1
    fi

    # Newer toolkit versions renamed `launch` -> `deploy`. Pick whichever the
    # pinned binary actually supports so the call sites use the right verb.
    if "$AGENTCORE_BIN" deploy --help >/dev/null 2>&1; then
        AGENTCORE_DEPLOY_SUBCMD="deploy"
    elif "$AGENTCORE_BIN" launch --help >/dev/null 2>&1; then
        AGENTCORE_DEPLOY_SUBCMD="launch"
    fi
    print_status "Using AgentCore CLI: $AGENTCORE_BIN (deploy verb: $AGENTCORE_DEPLOY_SUBCMD)"
}

# Function to build AWS CLI command with optional profile
aws_cmd() {
    if [ -n "$AWS_PROFILE" ]; then
        AWS_PAGER="" aws --profile "$AWS_PROFILE" "$@"
    else
        AWS_PAGER="" aws "$@"
    fi
}

# Put the deploy's AWS identity into the environment for the AgentCore CLI.
#
# `agentcore configure` and `agentcore launch` take no --profile flag — the
# toolkit resolves credentials through boto3's default chain. Without AWS_PROFILE
# exported into the subprocess it uses default credentials and fails with "AWS
# credentials are invalid" even when the rest of the deploy is authenticated.
# Call this inside the subshell that runs the CLI.
export_agentcore_aws_env() {
    local region="${1:-$AWS_REGION}"
    if [ -n "$AWS_PROFILE" ]; then
        export AWS_PROFILE
    fi
    if [ -n "$region" ]; then
        export AWS_REGION="$region"
        export AWS_DEFAULT_REGION="$region"
    fi
    return 0
}

# Function to check if stack exists
stack_exists() {
    aws_cmd cloudformation describe-stacks --stack-name "$1" --region "$AWS_REGION" > /dev/null 2>&1
}

# Function to get stack status
get_stack_status() {
    local stack_name="$1"
    aws_cmd cloudformation describe-stacks --stack-name "$stack_name" --region "$AWS_REGION" --query 'Stacks[0].StackStatus' --output text 2>/dev/null || echo "DOES_NOT_EXIST"
}

# Function to handle stacks in ROLLBACK_COMPLETE state
handle_rollback_complete() {
    local stack_name="$1"
    local stack_status=$(get_stack_status "$stack_name")
    
    if [ "$stack_status" = "ROLLBACK_COMPLETE" ] || [ "$stack_status" = "DELETE_FAILED" ]; then
        print_warning "Stack $stack_name is in $stack_status state, deleting before recreation..."
        
        # Delete the stack with force delete if it's in DELETE_FAILED state
        local delete_cmd="aws_cmd cloudformation delete-stack --stack-name $stack_name --region $AWS_REGION"
        if [ "$stack_status" = "DELETE_FAILED" ]; then
            delete_cmd="$delete_cmd --deletion-mode FORCE_DELETE_STACK"
            print_status "Using FORCE_DELETE_STACK mode for DELETE_FAILED stack"
        fi
        
        eval "$delete_cmd"
        
        # Wait for deletion to complete
        print_status "Waiting for stack deletion to complete..."
        aws_cmd cloudformation wait stack-delete-complete --stack-name "$stack_name" --region "$AWS_REGION"
        
        if [ $? -eq 0 ]; then
            print_success "✅ Stack $stack_name deleted successfully"
            return 0
        else
            print_error "❌ Failed to delete stack $stack_name"
            return 1
        fi
    fi
    
    return 0
}

# Function to check if IAM role exists
iam_role_exists() {
    local role_name="$1"
    aws_cmd iam get-role --role-name "$role_name" --region "$AWS_REGION" > /dev/null 2>&1
}

# Function to check if knowledge base exists
knowledge_base_exists() {
    local kb_name="$1"
    local kb_list=$(aws_cmd bedrock-agent list-knowledge-bases --region "$AWS_REGION" --query "knowledgeBaseSummaries[?name=='$kb_name'].knowledgeBaseId" --output text 2>/dev/null)
    [ -n "$kb_list" ] && [ "$kb_list" != "None" ]
}

# Function to check if agent exists
agent_exists() {
    local agent_name="$1"
    local agent_list=$(aws_cmd bedrock-agent list-agents --region "$AWS_REGION" --query "agentSummaries[?agentName=='$agent_name'].agentId" --output text 2>/dev/null)
    [ -n "$agent_list" ] && [ "$agent_list" != "None" ]
}

# Function to check if an agent is A2A-enabled
# Returns 0 (true) if agent has both use_handler_template=true AND protocol="A2A"
# Returns 1 (false) otherwise
is_a2a_agent() {
    local config_file="$1"
    
    # Check if config file exists
    if [ ! -f "$config_file" ]; then
        return 1
    fi
    
    # Extract use_handler_template and protocol values from config
    local use_handler=$(jq -r '.use_handler_template // false' "$config_file" 2>/dev/null)
    local protocol=$(jq -r '.protocol // ""' "$config_file" 2>/dev/null)
    
    # Check if both conditions are met for A2A
    if [[ "$use_handler" == "true" && "$protocol" == "A2A" ]]; then
        return 0  # Is A2A agent
    fi
    
    # Log warning if protocol is A2A but use_handler_template is false/missing
    if [[ "$protocol" == "A2A" && "$use_handler" != "true" ]]; then
        local agent_name=$(basename "$(dirname "$config_file")")
        print_warning "⚠️  Agent '$agent_name' has protocol=A2A but use_handler_template is not true"
        print_warning "    This agent will be treated as a standard agent. Set use_handler_template=true to enable A2A."
    fi
    
    return 1  # Not A2A agent
}

# Function to deploy A2A handler template to agent directory
# Copies a2ahandler.template.py to the agent's directory as handler.py
# Returns 0 on success, 1 on failure
deploy_a2a_handler() {
    local agent_dir="$1"
    local agent_name=$(basename "$agent_dir")
    
    print_status "Deploying A2A handler template for agent: $agent_name"
    
    # Define paths
    local template_path="${PROJECT_ROOT}/agentcore/a2ahandler.template.py"
    local target_path="${agent_dir}/handler.py"
    
    # Verify template file exists
    if [ ! -f "$template_path" ]; then
        print_error "❌ A2A handler template not found at: $template_path"
        print_error "   Expected location: agentcore/a2ahandler.template.py"
        print_error "   Please ensure the A2A handler template file exists before deploying A2A agents."
        return 1
    fi
    
    # Verify agent directory exists
    if [ ! -d "$agent_dir" ]; then
        print_error "❌ Agent directory not found: $agent_dir"
        return 1
    fi
    
    # Copy template to agent directory as handler.py
    print_status "Copying A2A handler template to: $target_path"
    if cp "$template_path" "$target_path"; then
        print_success "✅ A2A handler template deployed successfully for $agent_name"
        print_status "   Template variables and placeholders preserved for runtime substitution"
        return 0
    else
        print_error "❌ Failed to copy A2A handler template to $target_path"
        return 1
    fi

    
}

# Function to store A2A configuration in deployment tracking file
# Updates the .agentcore-agents-{stack-prefix}-{unique-id}.json file with A2A details
# Returns 0 on success, 1 on failure
store_a2a_configuration() {
    local agentcore_agent_name="$1"
    local agent_name="$2"
    local runtime_arn="${3:-}"
    local runtime_url="${4:-}"
    
    print_status "Storing A2A configuration for agent: $agentcore_agent_name"
    
    local tracking_file="${PROJECT_ROOT}/.agentcore-agents-${STACK_PREFIX}-${UNIQUE_ID}.json"
    
    # Check local tracking file first
    if [ ! -f "$tracking_file" ]; then
        print_warning "⚠️  Local AgentCore tracking file not found: $tracking_file"
        print_status "   Checking SSM Parameter Store for AgentCore configuration..."
        
        # Try to retrieve from SSM
        local ssm_param_name="/${STACK_PREFIX}/agentcore_values/${UNIQUE_ID}"
        local ssm_config
        
        if ssm_config=$(aws ssm get-parameter --name "$ssm_param_name" --with-decryption --query 'Parameter.Value' --output text 2>/dev/null); then
            print_success "✅ Found AgentCore configuration in SSM: $ssm_param_name"
            
            # Create local tracking file from SSM data
            echo "$ssm_config" > "$tracking_file"
            print_status "   Created local tracking file from SSM data"
        else
            print_error "❌ AgentCore configuration not found in SSM: $ssm_param_name"
            print_warning "   A2A configuration will not be persisted"
            return 1
        fi
    fi
    
    # Verify required A2A configuration variables are set
    if [[ -z "$POOL_ID" || "$POOL_ID" == "null" ]]; then
        print_error "❌ POOL_ID not set - cannot store A2A configuration"
        return 1
    fi
    
    if [[ -z "$CLIENT_ID" || "$CLIENT_ID" == "null" ]]; then
        print_error "❌ CLIENT_ID not set - cannot store A2A configuration"
        return 1
    fi
    
    if [[ -z "$DISCOVERY_URL" || "$DISCOVERY_URL" == "null" ]]; then
        print_error "❌ DISCOVERY_URL not set - cannot store A2A configuration"
        return 1
    fi
    
    # Use Python to update the JSON file with A2A configuration
    setup_python_environment
    
    local update_result
    update_result=$($PYTHON_CMD << EOF
import json
import sys
from datetime import datetime

tracking_file = "$tracking_file"
agent_name = "$agentcore_agent_name"
pool_id = "$POOL_ID"
client_id = "$CLIENT_ID"
discovery_url = "$DISCOVERY_URL"
runtime_arn = "$runtime_arn"
runtime_url = "$runtime_url"

try:
    # Read existing tracking file
    with open(tracking_file, 'r') as f:
        data = json.load(f)
    
    # Find the agent in deployed_agents array
    deployed_agents = data.get('deployed_agents', [])
    agent_found = False
    
    for agent in deployed_agents:
        if isinstance(agent, dict) and agent.get('name') == agent_name:
            # Update agent with A2A configuration (no bearer token — authenticate on demand)
            agent['protocol'] = 'A2A'
            agent['pool_id'] = pool_id
            agent['client_id'] = client_id
            agent['discovery_url'] = discovery_url
            agent['a2a_deployment_timestamp'] = datetime.utcnow().strftime('%Y-%m-%dT%H:%M:%SZ')
            
            # Remove stale bearer_token if present from previous deployments
            agent.pop('bearer_token', None)
            
            # Update runtime_arn and runtime_url if provided
            if runtime_arn:
                agent['runtime_arn'] = runtime_arn
            if runtime_url:
                agent['runtime_url'] = runtime_url
            
            agent_found = True
            print(f"Updated agent: {agent_name}", file=sys.stderr)
            print(f"  - protocol: A2A", file=sys.stderr)
            print(f"  - pool_id: {pool_id}", file=sys.stderr)
            print(f"  - client_id: {client_id}", file=sys.stderr)
            print(f"  - discovery_url: {discovery_url}", file=sys.stderr)
            if runtime_arn:
                print(f"  - runtime_arn: {runtime_arn}", file=sys.stderr)
            if runtime_url:
                print(f"  - runtime_url: {runtime_url}", file=sys.stderr)
            break
    
    if not agent_found:
        print(f"WARNING: Agent {agent_name} not found in local tracking file", file=sys.stderr)
        print(f"Available agents in local file: {[a.get('name') for a in deployed_agents if isinstance(a, dict)]}", file=sys.stderr)
        print(f"Checking SSM Parameter Store...", file=sys.stderr)
        
        # Try to retrieve from SSM
        import subprocess
        ssm_param_name = f"/$STACK_PREFIX/agentcore_values/$UNIQUE_ID"
        try:
            result = subprocess.run(
                ['aws', 'ssm', 'get-parameter', '--name', ssm_param_name, '--with-decryption', '--query', 'Parameter.Value', '--output', 'text'],
                capture_output=True,
                text=True,
                check=True
            )
            ssm_data = json.loads(result.stdout.strip())
            print(f"Found AgentCore configuration in SSM: {ssm_param_name}", file=sys.stderr)
            
            # Look for agent in SSM data
            ssm_agents = ssm_data.get('agents', [])
            for ssm_agent in ssm_agents:
                if isinstance(ssm_agent, dict) and ssm_agent.get('name') == agent_name:
                    # Update SSM agent data
                    ssm_agent['protocol'] = 'A2A'
                    ssm_agent['pool_id'] = pool_id
                    ssm_agent['client_id'] = client_id
                    ssm_agent['discovery_url'] = discovery_url
                    ssm_agent['a2a_deployment_timestamp'] = datetime.utcnow().strftime('%Y-%m-%dT%H:%M:%SZ')
                    
                    # Remove stale bearer_token if present from previous deployments
                    ssm_agent.pop('bearer_token', None)
                    
                    if runtime_arn:
                        ssm_agent['runtime_arn'] = runtime_arn
                    if runtime_url:
                        ssm_agent['runtime_url'] = runtime_url
                    
                    agent_found = True
                    print(f"Updated agent in SSM data: {agent_name}", file=sys.stderr)
                    
                    # Write updated SSM data back to SSM
                    updated_ssm_json = json.dumps(ssm_data)
                    subprocess.run(
                        ['aws', 'ssm', 'put-parameter', '--name', ssm_param_name, '--value', updated_ssm_json, '--type', 'SecureString', '--overwrite'],
                        capture_output=True,
                        text=True,
                        check=True
                    )
                    print(f"Updated SSM parameter: {ssm_param_name}", file=sys.stderr)
                    
                    # Also update local tracking file with SSM data
                    data = ssm_data
                    with open(tracking_file, 'w') as f:
                        json.dump(data, f, indent=2)
                    print(f"Synced local tracking file with SSM data", file=sys.stderr)
                    break
            
            if not agent_found:
                print(f"ERROR: Agent {agent_name} not found in SSM either", file=sys.stderr)
                print(f"Available agents in SSM: {[a.get('name') for a in ssm_agents if isinstance(a, dict)]}", file=sys.stderr)
                sys.exit(1)
                
        except subprocess.CalledProcessError as e:
            print(f"ERROR: Failed to retrieve from SSM: {e.stderr}", file=sys.stderr)
            sys.exit(1)
        except Exception as e:
            print(f"ERROR: Failed to process SSM data: {str(e)}", file=sys.stderr)
            import traceback
            traceback.print_exc(file=sys.stderr)
            sys.exit(1)
    
    # Write updated data back to file with proper formatting
    with open(tracking_file, 'w') as f:
        json.dump(data, f, indent=2)
    
    print("SUCCESS")
    sys.exit(0)
    
except Exception as e:
    print(f"ERROR: {str(e)}", file=sys.stderr)
    import traceback
    traceback.print_exc(file=sys.stderr)
    sys.exit(1)
EOF
)
    
    local exit_code=$?
    
    if [ $exit_code -eq 0 ] && [ "$update_result" = "SUCCESS" ]; then
        print_success "✅ A2A configuration stored successfully for: $agentcore_agent_name"
        print_status "   Configuration persisted to: $tracking_file"
        print_status "   Fields added:"
        print_status "     - protocol: A2A"
        print_status "     - pool_id: $POOL_ID"
        print_status "     - client_id: $CLIENT_ID"
        print_status "     - discovery_url: $DISCOVERY_URL"
        print_status "     - a2a_deployment_timestamp: $(date -u +"%Y-%m-%dT%H:%M:%SZ")"
        if [ -n "$runtime_arn" ]; then
            print_status "     - runtime_arn: $runtime_arn"
        fi
        if [ -n "$runtime_url" ]; then
            print_status "     - runtime_url: $runtime_url"
        fi
        return 0
    else
        print_error "❌ Failed to store A2A configuration for: $agentcore_agent_name"
        print_error "   Exit code: $exit_code"
        print_error "   Update result: $update_result"
        print_error "   Tracking file: $tracking_file"
        return 1
    fi
}

# Function to configure A2A protocol for an agent
# Executes agentcore configure command with A2A protocol setting
# Returns 0 on success, 1 on failure
prepare_a2a_handler() {
    local agent_dir="$1"
    local agent_name=$(basename "$agent_dir")
    
    print_status "Preparing A2A handler for agent: $agent_name (pre-deployment configuration)"
    
    # Verify agent directory exists
    if [ ! -d "$agent_dir" ]; then
        print_error "❌ Agent directory not found: $agent_dir"
        return 1
    fi
    
    # Verify handler.py exists in agent directory
    if [ ! -f "$agent_dir/handler.py" ]; then
        print_error "❌ handler.py not found in agent directory: $agent_dir"
        print_error "   A2A handler template must be deployed before configuring protocol"
        return 1
    fi
    
    # Ensure the pinned AgentCore CLI is available in the venv before using it.
    if [ ! -x "$AGENTCORE_BIN" ]; then
        setup_python_environment
    fi

    # Change to agent directory for agentcore configure command
    cd "$agent_dir" || {
        print_error "❌ Failed to change to agent directory: $agent_dir"
        return 1
    }
    
    print_status "Executing: $AGENTCORE_BIN configure -e handler.py --protocol A2A"
    
    # Execute agentcore configure command and capture output
    local configure_output
    local configure_exit_code
    configure_output=$(export_agentcore_aws_env && "$AGENTCORE_BIN" configure -e handler.py --protocol A2A 2>&1)
    configure_exit_code=$?
    
    # Return to project root
    cd "$PROJECT_ROOT" || {
        print_error "❌ Failed to return to project root directory"
        return 1
    }
    
    # Check if command succeeded
    if [ $configure_exit_code -eq 0 ]; then
        print_success "✅ A2A handler prepared successfully for agent: $agent_name"
        return 0
    else
        print_error "❌ Failed to prepare A2A handler for agent: $agent_name"
        print_error "AgentCore CLI exited with code: $configure_exit_code"
        print_error "AgentCore CLI output:"
        echo "$configure_output" >&2
        print_error ""
        print_error "Troubleshooting tips:"
        print_error "  1. Verify agentcore CLI is installed and in PATH"
        print_error "  2. Check that handler.py exists in agent directory"
        print_error "  3. Ensure handler.py is a valid A2A handler template"
        print_error "  4. Review AgentCore CLI documentation for handler preparation"
        return 1
    fi
}

# Function to set up Cognito auth configuration for A2A authentication
# Calls setup_bearer_token.sh to resolve Cognito resources and parses JSON output
# Returns 0 on success, 1 on failure
# Outputs: Sets global variables POOL_ID, CLIENT_ID, DISCOVERY_URL
setup_a2a_auth() {
    local agent_name="$1"
    
    print_status "Setting up A2A auth configuration for agent: $agent_name"
    
    # Define path to auth setup script
    local auth_setup_script="${PROJECT_ROOT}/agentcore/deployment/setup_bearer_token.sh"
    
    # Verify script exists
    if [ ! -f "$auth_setup_script" ]; then
        print_error "❌ Auth setup script not found at: $auth_setup_script"
        print_error "   Expected location: agentcore/deployment/setup_bearer_token.sh"
        print_error "   Please ensure the auth setup script exists before deploying A2A agents."
        return 1
    fi
    
    # Get demo user credentials from infrastructure stack or use defaults
    local demo_username="${DEMO_USER_EMAIL:-user@example.com}"
    local demo_password="demoUser123!"
    
    # Build command with appropriate parameters
    local auth_cmd="$auth_setup_script"
    auth_cmd="$auth_cmd --region $AWS_REGION"
    auth_cmd="$auth_cmd --stack-prefix $STACK_PREFIX"
    auth_cmd="$auth_cmd --unique-id $UNIQUE_ID"
    
    # Add AWS profile if specified
    if [ -n "$AWS_PROFILE" ]; then
        auth_cmd="$auth_cmd --profile $AWS_PROFILE"
    fi
    
    print_status "Executing auth setup script..."
    print_status "  Stack: ${STACK_PREFIX}-infrastructure-core"
    print_status "  Region: $AWS_REGION"
    
    # Execute the auth setup script and capture output
    local auth_output
    local auth_exit_code
    auth_output=$(eval "$auth_cmd")
    auth_exit_code=$?
    
    # Check if command succeeded
    if [ $auth_exit_code -ne 0 ]; then
        print_error "❌ Failed to set up A2A auth for agent: $agent_name"
        print_error "Auth setup script exited with code: $auth_exit_code"
        print_error "Script output:"
        echo "$auth_output" >&2
        return 1
    fi
    
    # Extract JSON from output
    local json_output="$auth_output"
    
    # Verify JSON is valid
    if ! echo "$json_output" | jq empty 2>/dev/null; then
        print_error "❌ Failed to parse auth config JSON output"
        print_error "Expected valid JSON, got:"
        echo "$json_output" >&2
        return 1
    fi
    
    # Parse JSON output and set global variables
    export POOL_ID=$(echo "$json_output" | jq -r '.pool_id')
    export CLIENT_ID=$(echo "$json_output" | jq -r '.client_id')
    export DISCOVERY_URL=$(echo "$json_output" | jq -r '.discovery_url')
    
    # Verify all required values were extracted
    if [[ -z "$POOL_ID" || "$POOL_ID" == "null" ]]; then
        print_error "❌ Failed to extract pool_id from JSON output"
        return 1
    fi
    
    if [[ -z "$CLIENT_ID" || "$CLIENT_ID" == "null" ]]; then
        print_error "❌ Failed to extract client_id from JSON output"
        return 1
    fi
    
    if [[ -z "$DISCOVERY_URL" || "$DISCOVERY_URL" == "null" ]]; then
        print_error "❌ Failed to extract discovery_url from JSON output"
        return 1
    fi
    
    print_success "✅ A2A auth configuration resolved successfully for agent: $agent_name"
    print_status "   Pool ID: $POOL_ID"
    print_status "   Client ID: $CLIENT_ID"
    print_status "   Discovery URL: $DISCOVERY_URL"
    
    return 0
}

# Function to check for resource conflicts before deployment
check_resource_conflicts() {
    local stack_name="$1"
    local template_file="$2"
    
    print_status "Checking for resource conflicts for stack: $stack_name"
    
    # If stack already exists, we're doing an update, so skip conflict checks
    if stack_exists "$stack_name"; then
        print_status "Stack exists - will attempt update"
        return 0
    fi
    
    # Extract resource names from template and check for conflicts
    # This is a basic implementation - could be enhanced with more sophisticated parsing
    local conflicts_found=false
    
    # Check for common IAM role naming patterns that might conflict
    if [[ "$template_file" == *"knowledge-base"* ]] || [[ "$template_file" == *"agent"* ]]; then
        # Extract potential role names from stack name pattern
        local base_name=$(echo "$stack_name" | sed "s/${STACK_PREFIX}-//g" | sed "s/-${UNIQUE_ID}//g")
        local potential_role_names=(
            "${STACK_PREFIX}-KB-${base_name}-Role-${UNIQUE_ID}"
            "${STACK_PREFIX}-${base_name}-Role-${UNIQUE_ID}"
            "BedrockExecutionRole-${STACK_PREFIX}-${base_name}-${UNIQUE_ID}"
        )
        
        for role_name in "${potential_role_names[@]}"; do
            if iam_role_exists "$role_name"; then
                print_warning "⚠️  IAM Role conflict detected: $role_name already exists"
                print_warning "This may cause deployment failure. Consider using a different UNIQUE_ID or cleaning up existing resources."
                conflicts_found=true
            fi
        done
    fi
    
    if [ "$conflicts_found" = true ]; then
        print_warning "Resource conflicts detected. Deployment may fail."
        if [ "$INTERACTIVE_MODE" = true ]; then
            printf "Continue with deployment anyway? (y/N): "
            read -r response
            if [[ ! "$response" =~ ^[Yy]$ ]]; then
                print_error "Deployment cancelled due to resource conflicts"
                exit 1
            fi
        fi
    fi
    
    return 0
}

# Function to wait for stack operation to complete
wait_for_stack() {
    local stack_name=$1
    local operation=$2
    
    print_status "Waiting for stack $stack_name to $operation..."
    
    aws_cmd cloudformation wait "stack-${operation}-complete" \
        --stack-name "$stack_name" \
        --region "$AWS_REGION"
    
    if [ $? -eq 0 ]; then
        print_status "Stack $stack_name ${operation} completed successfully"
    else
        local stack_status=$(aws_cmd cloudformation describe-stacks --stack-name "$stack_name" --region "$AWS_REGION" --query 'Stacks[0].StackStatus' --output text 2>/dev/null)
        print_error "Stack $stack_name ${operation} failed with status: $stack_status"
        print_error "Check the CloudFormation console for detailed error information:"
        print_error "https://${AWS_REGION}.console.aws.amazon.com/cloudformation/home?region=${AWS_REGION}#/stacks"
        exit 1
    fi
}

# Function to deploy a CloudFormation stack
deploy_stack() {
    local stack_name="$1"
    local template_file="$2"
    local parameters="$3"
    
    print_status "Deploying CloudFormation stack: $stack_name"
    print_status "Template: $template_file"
    
    # Check for resource conflicts before deployment
    check_resource_conflicts "$stack_name" "$template_file"
    
    # Check and handle problematic stack states
    if ! check_and_handle_stack_state "$stack_name" "deploy"; then
        print_error "Failed to handle stack state for: $stack_name"
        return 1
    fi
    
    # Check if stack exists
    if stack_exists "$stack_name"; then
        local stack_status=$(get_stack_status "$stack_name")
        print_status "Stack $stack_name already exists with status: $stack_status. Updating..."
        local operation="update"
        
        local update_cmd="aws_cmd cloudformation update-stack --stack-name $stack_name --template-body file://$template_file --region $AWS_REGION --capabilities CAPABILITY_IAM CAPABILITY_NAMED_IAM"
        
        if [ -n "$parameters" ]; then
            update_cmd="$update_cmd $parameters"
        fi
        
        # Capture the output and error from the update command
        local update_output
        local update_exit_code
        update_output=$(eval "$update_cmd" 2>&1)
        update_exit_code=$?
        
        if [ $update_exit_code -eq 0 ]; then
            wait_for_stack "$stack_name" "$operation"
            print_success "✅ Stack $stack_name updated successfully"
            return 0
        else
            # Check if the error is "No updates are to be performed"
            if echo "$update_output" | grep -q "No updates are to be performed"; then
                print_status "✅ Stack $stack_name is already up to date"
                return 0
            fi
            print_error "❌ Failed to update stack $stack_name"
            print_error "Error: $update_output"
            return $update_exit_code
        fi
    else
        print_status "Stack $stack_name does not exist. Creating..."
        local operation="create"
        
        local create_cmd="aws_cmd cloudformation create-stack --stack-name $stack_name --template-body file://$template_file --region $AWS_REGION --capabilities CAPABILITY_IAM CAPABILITY_NAMED_IAM"
        
        if [ -n "$parameters" ]; then
            create_cmd="$create_cmd $parameters"
        fi
        
        # Capture the output and error from the create command
        local create_output
        local create_exit_code
        create_output=$(eval "$create_cmd" 2>&1)
        create_exit_code=$?
        
        if [ $create_exit_code -eq 0 ]; then
            wait_for_stack "$stack_name" "$operation"
            print_success "✅ Stack $stack_name created successfully"
            return 0
        else
            print_error "❌ Failed to create stack $stack_name"
            print_error "Error: $create_output"
            return $create_exit_code
        fi
    fi
}

# Function to get CloudFormation stack output
get_stack_output() {
    local stack_name="$1"
    local output_key="$2"
    
    aws_cmd cloudformation describe-stacks \
        --stack-name "$stack_name" \
        --region "$AWS_REGION" \
        --query "Stacks[0].Outputs[?OutputKey=='$output_key'].OutputValue" \
        --output text 2>/dev/null || echo ""
}

# Function to orchestrate A2A agent deployment
# This function coordinates all A2A-specific deployment steps in the correct sequence
# Returns 0 on success, 1 on failure
deploy_a2a_agent() {
    local agent_name="$1"
    local agent_dir="$2"
    local agentcore_agent_name="$3"
    
    print_status "🔗 Starting A2A deployment orchestration for: $agent_name"
    print_status "   Agent directory: $agent_dir"
    print_status "   AgentCore name: $agentcore_agent_name"
    
    # Step 1: Detect A2A configuration
    local agent_config_file="${agent_dir}/config.json"
    if ! is_a2a_agent "$agent_config_file"; then
        print_error "❌ Agent is not configured for A2A deployment"
        print_error "   Expected: use_handler_template=true AND protocol=A2A in config.json"
        return 1
    fi
    print_status "✅ [1/6] A2A configuration detected"
    
    # Step 2: Set up A2A auth configuration
    if ! setup_a2a_auth "$agent_name"; then
        print_error "❌ [2/6] Failed to set up A2A auth configuration"
        print_error "   A2A deployment cannot proceed without Cognito credentials"
        return 1
    fi
    print_status "✅ [2/6] A2A auth configuration resolved"
    
    # Step 3: Copy A2A handler template
    if ! deploy_a2a_handler "$agent_dir"; then
        print_error "❌ [3/6] Failed to deploy A2A handler template"
        print_error "   A2A deployment cannot proceed without handler template"
        return 1
    fi
    print_status "✅ [3/6] A2A handler template deployed"
    
    # Step 4: Prepare A2A handler (local file configuration before deployment)
    # SKIP: The A2A handler template is already pre-configured for A2A protocol
    # Running 'agentcore configure' is not necessary and can hang
    print_status "⏭️  [4/6] Skipping A2A handler preparation (template already configured)"
    print_status "   A2A handler template is pre-configured with protocol=A2A"
    
    # Step 5: Deploy runtime (handled by build_and_deploy.sh)
    # Export A2A configuration for runtime deployment
    export A2A_POOL_ID="$POOL_ID"
    export A2A_CLIENT_ID="$CLIENT_ID"
    export A2A_DISCOVERY_URL="$DISCOVERY_URL"
    export A2A_PROTOCOL="A2A"
    
    print_status "✅ [5/6] A2A environment variables exported for runtime deployment"
    print_status "   Runtime deployment will be handled by build_and_deploy.sh"
    
    # Step 6: Configuration persistence will be handled after runtime deployment
    print_status "✅ [6/6] A2A orchestration complete - ready for runtime deployment"
    
    # Report A2A deployment status
    print_success "🎉 A2A deployment orchestration completed successfully for: $agent_name"
    print_status "   Next step: Runtime deployment via build_and_deploy.sh"
    print_status "   A2A Configuration:"
    print_status "     - Protocol: A2A"
    print_status "     - Pool ID: $POOL_ID"
    print_status "     - Client ID: $CLIENT_ID"
    print_status "     - Discovery URL: $DISCOVERY_URL"
    
    return 0
}

# Function to construct runtime URL from stored ARN
# Resolves A2A agent runtime URL from SSM Parameter Store
# Returns runtime URL on success, empty string on failure
get_a2a_runtime_url() {
    local agentcore_agent_name="$1"
    
    print_status "Resolving runtime URL for A2A agent: $agentcore_agent_name"
    
    # Retrieve AgentCore configuration from SSM Parameter Store
    local parameter_name="/${STACK_PREFIX}/agentcore_values/${UNIQUE_ID}"
    
    print_status "Retrieving configuration from SSM: $parameter_name"
    
    local ssm_config
    ssm_config=$(aws ssm get-parameter \
        --name "$parameter_name" \
        --with-decryption \
        --region "$AWS_REGION" \
        --query 'Parameter.Value' \
        --output text 2>/dev/null)
    
    if [ -z "$ssm_config" ]; then
        print_error "❌ Failed to retrieve AgentCore configuration from SSM"
        print_error "   Parameter: $parameter_name"
        return 1
    fi
    
    # Extract runtime ARN for the specific agent
    local runtime_arn
    runtime_arn=$(echo "$ssm_config" | jq -r ".agents[] | select(.name == \"$agentcore_agent_name\") | .runtime_arn" 2>/dev/null)
    
    if [[ -z "$runtime_arn" || "$runtime_arn" == "null" ]]; then
        print_error "❌ Runtime ARN not found for agent: $agentcore_agent_name"
        print_error "   Agent may not be deployed or SSM configuration is incomplete"
        return 1
    fi
    
    print_status "Found runtime ARN: $runtime_arn"
    
    # Method 1: Construct runtime URL from ARN
    print_status "Attempting Method 1: Construct URL from ARN..."
    
    # Extract region from ARN (format: arn:aws:bedrock-agentcore:REGION:ACCOUNT:runtime/RUNTIME_ID)
    local region
    region=$(echo "$runtime_arn" | cut -d':' -f4)
    
    if [[ -z "$region" ]]; then
        print_warning "⚠️  Could not extract region from ARN, using default: $AWS_REGION"
        region="$AWS_REGION"
    fi
    
    # URL-encode the runtime ARN
    local encoded_arn
    encoded_arn=$(python3 -c "import urllib.parse; print(urllib.parse.quote('$runtime_arn', safe=''))")
    
    if [[ -z "$encoded_arn" ]]; then
        print_error "❌ Failed to URL-encode runtime ARN"
    else
        # Construct runtime URL
        local runtime_url="https://bedrock-agentcore.${region}.amazonaws.com/runtimes/${encoded_arn}/invocations"
        
        print_success "✅ Method 1 succeeded: Constructed runtime URL from ARN"
        print_status "   Runtime URL: $runtime_url"
        echo "$runtime_url"
        return 0
    fi
    
    # Method 2: Fallback — construct URL directly from ARN components
    print_status "Attempting Method 2: Direct ARN-based URL construction..."
    
    # Extract runtime ID from ARN (format: arn:aws:bedrock-agentcore:REGION:ACCOUNT:runtime/RUNTIME_ID)
    local runtime_id
    runtime_id=$(echo "$runtime_arn" | sed 's|.*runtime/||')
    
    if [[ -n "$runtime_id" ]]; then
        local runtime_url="https://bedrock-agentcore.${region}.amazonaws.com/runtimes/${runtime_id}/invocations"
        print_success "✅ Method 2 succeeded: Constructed runtime URL from ARN components"
        print_status "   Runtime URL: $runtime_url"
        echo "$runtime_url"
        return 0
    fi
    
    print_error "❌ Both resolution methods failed for agent: $agentcore_agent_name"
    return 1
}

# Function to check and handle stacks in problematic states before deployment
check_and_handle_stack_state() {
    local stack_name="$1"
    local operation="${2:-deploy}"  # deploy, update, or create
    
    local stack_status=$(get_stack_status "$stack_name")
    
    case "$stack_status" in
        "ROLLBACK_COMPLETE"|"CREATE_FAILED"|"ROLLBACK_FAILED"|"DELETE_FAILED")
            print_warning "Stack $stack_name is in $stack_status state"
            
            if [ "$operation" = "deploy" ] || [ "$operation" = "create" ]; then
                print_status "Deleting stack $stack_name before recreation..."
                
                # Use force delete for DELETE_FAILED stacks
                local delete_cmd="aws_cmd cloudformation delete-stack --stack-name $stack_name --region $AWS_REGION"
                if [ "$stack_status" = "DELETE_FAILED" ]; then
                    delete_cmd="$delete_cmd --deletion-mode FORCE_DELETE_STACK"
                    print_status "Using FORCE_DELETE_STACK mode for DELETE_FAILED stack"
                fi
                
                eval "$delete_cmd"
                
                print_status "Waiting for stack deletion to complete..."
                if aws_cmd cloudformation wait stack-delete-complete --stack-name "$stack_name" --region "$AWS_REGION"; then
                    print_success "✅ Stack $stack_name deleted successfully"
                    return 0
                else
                    print_error "❌ Failed to delete stack $stack_name"
                    return 1
                fi
            fi
            ;;
        "DELETE_IN_PROGRESS"|"CREATE_IN_PROGRESS"|"UPDATE_IN_PROGRESS")
            print_warning "Stack $stack_name is currently in progress ($stack_status)"
            print_status "Waiting for current operation to complete..."
            
            # Wait for the current operation to complete
            case "$stack_status" in
                "DELETE_IN_PROGRESS")
                    aws_cmd cloudformation wait stack-delete-complete --stack-name "$stack_name" --region "$AWS_REGION"
                    ;;
                "CREATE_IN_PROGRESS")
                    aws_cmd cloudformation wait stack-create-complete --stack-name "$stack_name" --region "$AWS_REGION"
                    ;;
                "UPDATE_IN_PROGRESS")
                    aws_cmd cloudformation wait stack-update-complete --stack-name "$stack_name" --region "$AWS_REGION"
                    ;;
            esac
            
            return $?
            ;;
        "DOES_NOT_EXIST")
            # Stack doesn't exist, which is fine for create operations
            return 0
            ;;
        "CREATE_COMPLETE"|"UPDATE_COMPLETE")
            # Stack is in a good state
            return 0
            ;;
        *)
            print_warning "Stack $stack_name is in unexpected state: $stack_status"
            return 0
            ;;
    esac
}

# Function to initialize or load unique ID
initialize_unique_id() {
    # If UNIQUE_ID was provided via command line, use it and save to file
    if [ -n "$UNIQUE_ID" ]; then
        # Validate the provided unique ID format
        if [[ "$UNIQUE_ID" =~ ^[a-z0-9]{6}$ ]]; then
            local id_file="${PROJECT_ROOT}/.unique-id-${STACK_PREFIX}-${AWS_REGION}"
            echo "$UNIQUE_ID" > "$id_file"
            print_status "Using provided unique ID: $UNIQUE_ID"
        else
            print_error "Invalid unique ID format. Must be 6 characters (lowercase letters and numbers only)"
            exit 1
        fi
    else
        local id_file="${PROJECT_ROOT}/.unique-id-${STACK_PREFIX}-${AWS_REGION}"
        
        if [ "$CLEAN_DEPLOYMENT" = true ]; then
            # Generate new unique ID for clean deployment
            setup_python_environment
            UNIQUE_ID=$($PYTHON_CMD -c "import random, string; print(''.join(random.choices(string.ascii_lowercase + string.digits, k=6)))")
            echo "$UNIQUE_ID" > "$id_file"
            print_status "Generated new unique ID for clean deployment: $UNIQUE_ID"
        else
            # Try to load existing unique ID
            if [ -f "$id_file" ]; then
                UNIQUE_ID=$(cat "$id_file" 2>/dev/null)
                if [ -n "$UNIQUE_ID" ] && [[ "$UNIQUE_ID" =~ ^[a-z0-9]{6}$ ]]; then
                    print_status "Loaded existing unique ID: $UNIQUE_ID"
                else
                    print_warning "Invalid unique ID in file, generating new one"
                    setup_python_environment
                    UNIQUE_ID=$($PYTHON_CMD -c "import random, string; print(''.join(random.choices(string.ascii_lowercase + string.digits, k=6)))")
                    echo "$UNIQUE_ID" > "$id_file"
                    print_status "Generated new unique ID: $UNIQUE_ID"
                fi
            else
                if [ "$RESUME_AT_STEP" != "1" ]; then
                    print_error "Resuming at step $RESUME_AT_STEP but $id_file does not exist."
                    print_error "Pass the ID of the deployment you are resuming: --unique-id <id>"
                    exit 1
                fi
                print_warning "No existing unique ID found, generating new one"
                setup_python_environment
                UNIQUE_ID=$($PYTHON_CMD -c "import random, string; print(''.join(random.choices(string.ascii_lowercase + string.digits, k=6)))")
                echo "$UNIQUE_ID" > "$id_file"
                print_status "Generated new unique ID: $UNIQUE_ID"
            fi
        fi
    fi
    
    # Validate that the unique ID will create unique resource names
    validate_unique_id
}


# Function to validate unique ID doesn't conflict with existing resources
validate_unique_id() {
    print_status "Validating unique ID for resource conflicts..."
    
    # Check for potential IAM role conflicts
    local test_role_name="BedrockExecutionRole-${STACK_PREFIX}-test-${UNIQUE_ID}"
    if iam_role_exists "$test_role_name"; then
        print_warning "⚠️  Potential IAM role naming conflict detected with unique ID: $UNIQUE_ID"
        
        if [ "$INTERACTIVE_MODE" = true ]; then
            printf "Generate a new unique ID to avoid conflicts? (Y/n): "
            read -r response
            if [[ ! "$response" =~ ^[Nn]$ ]]; then
                # Generate new unique ID
                setup_python_environment
                UNIQUE_ID=$($PYTHON_CMD -c "import random, string; print(''.join(random.choices(string.ascii_lowercase + string.digits, k=6)))")
                local id_file="${PROJECT_ROOT}/.unique-id-${STACK_PREFIX}-${AWS_REGION}"
                echo "$UNIQUE_ID" > "$id_file"
                print_status "Generated new unique ID to avoid conflicts: $UNIQUE_ID"
                
                # Recursively validate the new ID (with a depth limit)
                local validation_depth="${VALIDATION_DEPTH:-0}"
                if [ "$validation_depth" -lt 3 ]; then
                    export VALIDATION_DEPTH=$((validation_depth + 1))
                    validate_unique_id
                    unset VALIDATION_DEPTH
                fi
            fi
        fi
    fi
}

# Function to validate deployment readiness
validate_deployment_readiness() {
    print_step "Step 0: Validating deployment readiness..."
    
    local validation_errors=0
    
    # Check if required files exist
    local required_files=(
        "${PROJECT_ROOT}/cloudformation/infrastructure-core.yml"
        "${PROJECT_ROOT}/cloudformation/infrastructure-services.yml"
        "${PROJECT_ROOT}/cloudformation/generic-configs/knowledgebases/knowledgebases-with-datasources.json"
    )
    
    for file in "${required_files[@]}"; do
        if [ ! -f "$file" ]; then
            print_error "Required file not found: $file"
            validation_errors=$((validation_errors + 1))
        fi
    done
    
    # Check for existing stacks that might conflict
    print_status "Checking for existing CloudFormation stacks..."
    local existing_stacks=$(aws_cmd cloudformation list-stacks \
        --region "$AWS_REGION" \
        --stack-status-filter CREATE_COMPLETE UPDATE_COMPLETE UPDATE_ROLLBACK_COMPLETE DELETE_FAILED \
        --query "StackSummaries[?contains(StackName, '${STACK_PREFIX}-')].StackName" \
        --output text 2>/dev/null)
    
    if [ -n "$existing_stacks" ] && [ "$existing_stacks" != "None" ]; then
        print_warning "Found existing stacks with prefix '${STACK_PREFIX}-':"
        for stack in $existing_stacks; do
            print_warning "  - $stack"
        done
        
        if [ "$CLEAN_DEPLOYMENT" = true ]; then
            print_warning "⚠️  Clean deployment requested but existing stacks found!"
            print_warning "This may cause resource conflicts. Consider:"
            print_warning "  1. Using --cleanup to remove existing resources first"
            print_warning "  2. Using a different --stack-prefix"
            print_warning "  3. Setting CLEAN_DEPLOYMENT=false to update existing resources"
            
            if [ "$INTERACTIVE_MODE" = true ]; then
                printf "Continue with deployment despite existing stacks? (y/N): "
                read -r response
                if [[ ! "$response" =~ ^[Yy]$ ]]; then
                    print_error "Deployment cancelled due to existing stack conflicts"
                    exit 1
                fi
            fi
        fi
    fi
    
    # Check AWS credentials and permissions
    print_status "Validating AWS credentials and permissions..."
    if ! aws_cmd sts get-caller-identity --region "$AWS_REGION" > /dev/null 2>&1; then
        print_error "AWS credentials not configured or invalid"
        validation_errors=$((validation_errors + 1))
    fi
    
    # Check Bedrock service availability in region
    if ! aws_cmd bedrock list-foundation-models --region "$AWS_REGION" > /dev/null 2>&1; then
        print_warning "⚠️  Bedrock service may not be available in region $AWS_REGION"
        print_warning "Please ensure Bedrock is enabled in your AWS account and region"
    fi
    
    if [ $validation_errors -gt 0 ]; then
        print_error "Validation failed with $validation_errors errors. Please fix the issues above before proceeding."
        exit 1
    fi
    
    print_success "✅ Deployment readiness validation passed"
}

# Function to check service quotas and auto-adjust
check_and_adjust_service_quotas() {
    print_step "Step 1: Checking and adjusting AWS service quotas..."
    
    # Check Bedrock Agent Knowledge Bases per Agent quota (L-13143995)
    print_status "Checking Bedrock Agent quotas..."
    
    local quota_check=$(aws_cmd service-quotas get-service-quota \
        --service-code bedrock \
        --quota-code L-13143995 \
        --region "$AWS_REGION" 2>/dev/null || echo "")
    
    if [ -n "$quota_check" ] && echo "$quota_check" | jq -e '.Quota.Value' >/dev/null 2>&1; then
        local current_quota=$(echo "$quota_check" | jq -r '.Quota.Value' 2>/dev/null)
        local required_quota=5  # We need up to 5 knowledge bases per agent
        
        if [ $(echo "$current_quota < $required_quota" | bc -l 2>/dev/null || echo "1") -eq 1 ]; then
            print_warning "Current quota ($current_quota) is below required ($required_quota). Requesting increase..."
            
            # Check for existing requests
            local existing_request=$(aws_cmd service-quotas list-requested-service-quota-change-history \
                --service-code bedrock \
                --region "$AWS_REGION" \
                --query "RequestedQuotas[?QuotaCode=='L-13143995' && Status=='PENDING'].RequestId" \
                --output text 2>/dev/null || echo "")
            
            if [ -z "$existing_request" ] || [ "$existing_request" = "None" ]; then
                local request_result=$(aws_cmd service-quotas request-service-quota-increase \
                    --service-code bedrock \
                    --quota-code L-13143995 \
                    --desired-value $required_quota \
                    --region "$AWS_REGION" 2>&1 || echo "ERROR")
                
                if [ "$request_result" != "ERROR" ]; then
                    local request_id=$(echo "$request_result" | jq -r '.RequestedQuota.Id' 2>/dev/null || echo "")
                    print_success "✅ Quota increase request submitted: $request_id"
                    print_warning "⚠️  Deployment may fail if quota is not approved quickly"
                else
                    print_warning "⚠️  Could not request quota increase automatically"
                fi
            else
                print_status "Existing quota increase request found: $existing_request"
            fi
        else
            print_success "✅ Knowledge bases per agent quota is sufficient: $current_quota"
        fi
    else
        print_warning "Could not retrieve service quota information"
    fi
}

# Function to prompt for demo user email
prompt_for_demo_email() {
    if [ -z "$DEMO_USER_EMAIL" ]; then
        while true; do
            printf "Enter email address for demo user login: "
            read -r email_input
            if [[ "$email_input" =~ ^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$ ]]; then
                DEMO_USER_EMAIL="$email_input"
                break
            else
                print_error "Please enter a valid email address"
            fi
        done
    fi
    
    print_status "Demo user email: $DEMO_USER_EMAIL"
}

# =============================================================================
# Sign-in with SSO. The core stack registers the OIDC identity provider and the
# hosted UI domain from its Sso* parameters. These helpers decide those parameters
# for a run and print what the identity provider needs.
# =============================================================================

# Stop on SSO inputs that cannot work together, before any AWS call.
validate_sso_inputs() {
    local given_count=0
    local missing=""
    if [ -n "$SSO_PROVIDER" ]; then given_count=$((given_count + 1)); else missing="$missing --sso-provider (SSO_PROVIDER)"; fi
    if [ -n "$SSO_ISSUER_URL" ]; then given_count=$((given_count + 1)); else missing="$missing --sso-issuer (SSO_ISSUER_URL)"; fi
    if [ -n "$SSO_CLIENT_ID" ]; then given_count=$((given_count + 1)); else missing="$missing --sso-client-id (SSO_CLIENT_ID)"; fi
    if [ -n "$SSO_CLIENT_SECRET_NAME" ]; then given_count=$((given_count + 1)); else missing="$missing --sso-client-secret-name (SSO_CLIENT_SECRET_NAME)"; fi

    if [ "$given_count" -gt 0 ] && [ "$given_count" -lt 4 ]; then
        print_error "SSO needs all four of --sso-provider, --sso-issuer, --sso-client-id and --sso-client-secret-name."
        print_error "Missing:${missing}"
        exit 1
    fi
    if [ "$SSO_DISABLE" = true ] && [ "$given_count" -gt 0 ]; then
        print_error "--disable-sso turns SSO off and cannot be combined with the other --sso-* settings."
        exit 1
    fi

    # Values are double-quoted for the AWS CLI shorthand syntax, which has no way to
    # carry these two characters inside a quoted value.
    local entry setting value
    for entry in "--sso-provider|$SSO_PROVIDER" "--sso-issuer|$SSO_ISSUER_URL" \
        "--sso-client-id|$SSO_CLIENT_ID" "--sso-client-secret-name|$SSO_CLIENT_SECRET_NAME" \
        "--sso-scopes|$SSO_SCOPES" "--sso-label|$SSO_LABEL"; do
        setting="${entry%%|*}"
        value="${entry#*|}"
        case "$value" in
            *\"*|*\\*)
                print_error "$setting cannot contain a double quote or a backslash."
                exit 1
                ;;
        esac
    done

    if [ "$SSO_ONLY" != true ] && [ "$RESUME_AT_STEP" -gt 2 ] 2>/dev/null; then
        if [ "$given_count" -gt 0 ] || [ "$SSO_DISABLE" = true ] || [ -n "$SSO_SCOPES" ] || [ -n "$SSO_LABEL" ]; then
            print_warning "The SSO settings change the core stack, which this run skips (it resumes at step $RESUME_AT_STEP)."
            print_warning "Run with --sso-only to apply them."
        fi
    fi
}

# One --parameters entry for deploy_stack. deploy_stack runs its command through eval,
# so the entry is shell-quoted, and the value is double-quoted for the AWS CLI
# shorthand syntax so that spaces, commas and apostrophes survive.
cfn_parameter() {
    printf ' %q' "ParameterKey=$1,ParameterValue=\"$2\""
}

cfn_previous_parameter() {
    printf ' %q' "ParameterKey=$1,UsePreviousValue=true"
}

# Confirm the client secret exists without reading it. Only CloudFormation reads the
# value, through the dynamic reference in the core template.
check_sso_secret() {
    local check_output
    if check_output=$(aws_cmd secretsmanager describe-secret --secret-id "$SSO_CLIENT_SECRET_NAME" \
            --region "$AWS_REGION" --query 'Name' --output text 2>&1); then
        print_status "SSO client secret found in Secrets Manager: $SSO_CLIENT_SECRET_NAME ($AWS_REGION)"
        return 0
    fi
    if printf '%s' "$check_output" | grep -q "ResourceNotFoundException"; then
        print_error "Secrets Manager secret '$SSO_CLIENT_SECRET_NAME' was not found in $AWS_REGION."
        print_error "Store the identity provider's client secret in it first (docs/SSO_SETUP_GUIDE.md), or correct --sso-client-secret-name."
    else
        print_error "Could not check Secrets Manager secret '$SSO_CLIENT_SECRET_NAME' in $AWS_REGION: $check_output"
    fi
    exit 1
}

# Set POOL_DOMAIN_PREFIX to the user pool's prefix domain, or empty when it has none.
# Returns 1 when the pool cannot be read, with the CLI's error in POOL_DOMAIN_ERROR.
read_pool_domain_prefix() {
    local user_pool_id="$1"
    local output
    POOL_DOMAIN_PREFIX=""
    POOL_DOMAIN_ERROR=""
    if ! output=$(aws_cmd cognito-idp describe-user-pool --user-pool-id "$user_pool_id" \
            --region "$AWS_REGION" --query 'UserPool.Domain' --output text 2>&1); then
        POOL_DOMAIN_ERROR="$output"
        return 1
    fi
    if [ "$output" != "None" ]; then
        POOL_DOMAIN_PREFIX="$output"
    fi
    return 0
}

# Set SSO_EXISTING_DOMAIN to the prefix of a hosted UI domain that the user pool
# already has and the stack did not create (the Quick MCP Gateway phase can add one).
# The stack then reuses it, since a pool holds only one prefix domain.
resolve_sso_existing_domain() {
    local stack_name="$1"
    local user_pool_id resource_check
    SSO_EXISTING_DOMAIN=""
    user_pool_id=$(get_stack_output "$stack_name" "UserPoolId")
    if [ -z "$user_pool_id" ] || [ "$user_pool_id" = "None" ]; then
        return 0
    fi
    if ! read_pool_domain_prefix "$user_pool_id"; then
        print_error "Could not read the hosted UI domain of user pool $user_pool_id: $POOL_DOMAIN_ERROR"
        exit 1
    fi
    if [ -z "$POOL_DOMAIN_PREFIX" ]; then
        return 0
    fi
    if resource_check=$(aws_cmd cloudformation describe-stack-resource --stack-name "$stack_name" \
            --logical-resource-id SsoHostedUiDomain --region "$AWS_REGION" 2>&1); then
        return 0
    fi
    # Only a definite "not in this stack" may hand the domain over: passing it while the
    # stack owns it would make CloudFormation delete the domain.
    if ! printf '%s' "$resource_check" | grep -q "does not exist"; then
        print_error "Could not check whether $stack_name created the hosted UI domain: $resource_check"
        exit 1
    fi
    SSO_EXISTING_DOMAIN="$POOL_DOMAIN_PREFIX"
}

# Decide what this run does with SSO (SSO_MODE) and build the core stack's SSO
# parameters for deploy_stack (SSO_STACK_PARAMETERS):
#   off   --disable-sso: every SSO parameter is cleared, so the stack removes SSO.
#   on    all four SSO inputs: their values; scopes and label default when not given.
#   keep  no inputs, on a stack that has the SSO parameters: they keep their values.
#   none  no inputs, on a new stack or one deployed before SSO existed: SSO stays off.
# An update that omits a parameter resets it to the template default, which is why
# keep passes UsePreviousValue rather than nothing.
prepare_sso_parameters() {
    local stack_name="$1"
    local stack_keys="" key kept_provider
    SSO_STACK_PARAMETERS=""
    SSO_MODE="none"

    if stack_exists "$stack_name"; then
        if ! stack_keys=$(aws_cmd cloudformation describe-stacks --stack-name "$stack_name" \
                --region "$AWS_REGION" --query 'Stacks[0].Parameters[].ParameterKey' --output text 2>&1); then
            print_error "Could not read the parameters of $stack_name: $stack_keys"
            exit 1
        fi
        stack_keys=" $(printf '%s' "$stack_keys" | tr '\t\n' '  ') "
    fi

    if [ "$SSO_DISABLE" = true ]; then
        SSO_MODE="off"
        SSO_STACK_PARAMETERS="$(cfn_parameter SsoProviderName "")$(cfn_parameter SsoIssuerUrl "")"
        SSO_STACK_PARAMETERS="$SSO_STACK_PARAMETERS$(cfn_parameter SsoClientId "")$(cfn_parameter SsoClientSecretName "")"
        SSO_STACK_PARAMETERS="$SSO_STACK_PARAMETERS$(cfn_parameter SsoScopes "$SSO_DEFAULT_SCOPES")"
        SSO_STACK_PARAMETERS="$SSO_STACK_PARAMETERS$(cfn_parameter SsoButtonLabel "$SSO_DEFAULT_LABEL")"
        SSO_STACK_PARAMETERS="$SSO_STACK_PARAMETERS$(cfn_parameter SsoExistingDomain "")"
        print_status "SSO: turning off. The stack removes its identity provider and the UI its SSO button."
        return 0
    fi

    # validate_sso_inputs has checked that the provider comes with the other three.
    if [ -n "$SSO_PROVIDER" ]; then
        check_sso_secret
        resolve_sso_existing_domain "$stack_name"
        SSO_MODE="on"
        SSO_STACK_PARAMETERS="$(cfn_parameter SsoProviderName "$SSO_PROVIDER")$(cfn_parameter SsoIssuerUrl "$SSO_ISSUER_URL")"
        SSO_STACK_PARAMETERS="$SSO_STACK_PARAMETERS$(cfn_parameter SsoClientId "$SSO_CLIENT_ID")"
        SSO_STACK_PARAMETERS="$SSO_STACK_PARAMETERS$(cfn_parameter SsoClientSecretName "$SSO_CLIENT_SECRET_NAME")"
        SSO_STACK_PARAMETERS="$SSO_STACK_PARAMETERS$(cfn_parameter SsoScopes "${SSO_SCOPES:-$SSO_DEFAULT_SCOPES}")"
        SSO_STACK_PARAMETERS="$SSO_STACK_PARAMETERS$(cfn_parameter SsoButtonLabel "${SSO_LABEL:-$SSO_DEFAULT_LABEL}")"
        SSO_STACK_PARAMETERS="$SSO_STACK_PARAMETERS$(cfn_parameter SsoExistingDomain "$SSO_EXISTING_DOMAIN")"
        print_status "SSO: turning on with identity provider $SSO_PROVIDER (issuer $SSO_ISSUER_URL)"
        if [ -n "$SSO_EXISTING_DOMAIN" ]; then
            print_status "SSO: reusing the user pool's hosted UI domain $SSO_EXISTING_DOMAIN"
        fi
        return 0
    fi

    case "$stack_keys" in
        *" SsoProviderName "*) ;;
        *)
            if [ -n "$SSO_SCOPES" ] || [ -n "$SSO_LABEL" ]; then
                print_warning "SSO: --sso-scopes and --sso-label apply only while SSO is on; they are not used on this run."
            fi
            print_status "SSO: off. The values an identity provider needs are printed after the core stack deploys."
            return 0
            ;;
    esac

    SSO_MODE="keep"
    # A failed read stops the run: treating SSO as off would clear SsoExistingDomain, and
    # the stack would then try to create a second domain next to a reused one.
    if ! kept_provider=$(aws_cmd cloudformation describe-stacks --stack-name "$stack_name" --region "$AWS_REGION" \
            --query "Stacks[0].Parameters[?ParameterKey=='SsoProviderName'].ParameterValue" --output text 2>&1); then
        print_error "Could not read the SSO settings of $stack_name: $kept_provider"
        exit 1
    fi
    if [ "$kept_provider" = "None" ]; then
        kept_provider=""
    fi
    if [ -n "$kept_provider" ]; then
        resolve_sso_existing_domain "$stack_name"
    else
        SSO_EXISTING_DOMAIN=""
    fi

    for key in SsoProviderName SsoIssuerUrl SsoClientId SsoClientSecretName SsoScopes SsoButtonLabel; do
        if [ "$key" = "SsoScopes" ] && [ -n "$SSO_SCOPES" ]; then
            SSO_STACK_PARAMETERS="$SSO_STACK_PARAMETERS$(cfn_parameter SsoScopes "$SSO_SCOPES")"
        elif [ "$key" = "SsoButtonLabel" ] && [ -n "$SSO_LABEL" ]; then
            SSO_STACK_PARAMETERS="$SSO_STACK_PARAMETERS$(cfn_parameter SsoButtonLabel "$SSO_LABEL")"
        else
            # UsePreviousValue is rejected for a key the deployed template did not have;
            # leaving that key out gives it the template default.
            case "$stack_keys" in
                *" $key "*) SSO_STACK_PARAMETERS="$SSO_STACK_PARAMETERS$(cfn_previous_parameter "$key")" ;;
            esac
        fi
    done
    SSO_STACK_PARAMETERS="$SSO_STACK_PARAMETERS$(cfn_parameter SsoExistingDomain "$SSO_EXISTING_DOMAIN")"

    if [ -n "$kept_provider" ]; then
        print_status "SSO: keeping the stack's settings (on, identity provider $kept_provider)"
    else
        print_status "SSO: keeping the stack's settings (off)"
    fi
    return 0
}

# Say whether the hosted UI domain prefix the stack would create is free.
sso_domain_availability() {
    local domain_prefix="$1"
    local owner
    case "$domain_prefix" in
        *aws*|*amazon*|*cognito*)
            printf '%s' "not usable: Cognito rejects a domain prefix that contains aws, amazon or cognito"
            return 0
            ;;
    esac
    if ! owner=$(aws_cmd cognito-idp describe-user-pool-domain --domain "$domain_prefix" \
            --region "$AWS_REGION" --query 'DomainDescription.UserPoolId' --output text 2>/dev/null); then
        printf '%s' "availability unknown: the domain lookup failed"
        return 0
    fi
    if [ -z "$owner" ] || [ "$owner" = "None" ]; then
        printf '%s' "free; the stack creates it when SSO is turned on"
    else
        printf '%s' "taken by another user pool; the stack cannot create it"
    fi
}

# Print what the identity provider's client registration needs: the user pool id, the
# hosted UI domain and the redirect URI. Printed on deploys without SSO too, so the
# client can be registered before SSO is turned on.
print_sso_setup() {
    local core_stack="${STACK_PREFIX}-infrastructure-core"
    local user_pool_id hosted_ui_domain provider_name domain_prefix domain_note=""
    user_pool_id=$(get_stack_output "$core_stack" "UserPoolId")
    if [ -z "$user_pool_id" ] || [ "$user_pool_id" = "None" ]; then
        print_warning "SSO setup: $core_stack has no user pool output"
        return 0
    fi
    hosted_ui_domain=$(get_stack_output "$core_stack" "HostedUiDomain")
    provider_name=$(get_stack_output "$core_stack" "SsoProviderName")

    if [ -n "$hosted_ui_domain" ] && [ "$hosted_ui_domain" != "None" ]; then
        domain_prefix="${hosted_ui_domain%%.*}"
    elif ! read_pool_domain_prefix "$user_pool_id"; then
        print_warning "SSO setup: could not read the hosted UI domain of user pool $user_pool_id: $POOL_DOMAIN_ERROR"
        return 0
    elif [ -n "$POOL_DOMAIN_PREFIX" ]; then
        domain_prefix="$POOL_DOMAIN_PREFIX"
        domain_note="the user pool's existing domain, which SSO reuses"
    else
        domain_prefix="${STACK_PREFIX}-${UNIQUE_ID}"
        domain_note=$(sso_domain_availability "$domain_prefix")
    fi

    local domain_host="${domain_prefix}.auth.${AWS_REGION}.amazoncognito.com"
    echo ""
    print_status "SSO SETUP (values for the identity provider's client registration):"
    print_status "  User pool ID:     $user_pool_id"
    print_status "  Hosted UI domain: ${domain_host}${domain_note:+ ($domain_note)}"
    print_status "  Redirect URI:     https://${domain_host}/oauth2/idpresponse"
    if [ -n "$provider_name" ] && [ "$provider_name" != "None" ]; then
        print_status "  SSO:              on, identity provider $provider_name"
    else
        print_status "  SSO:              off (docs/SSO_SETUP_GUIDE.md turns it on)"
    fi
    echo ""
}

# UsePreviousValue entries for the core stack's non-SSO parameters, limited to keys
# that both the stack and the current template have, since CloudFormation rejects
# UsePreviousValue for any other key.
previous_non_sso_parameters() {
    local stack_name="$1"
    local template_file="$2"
    local stack_keys template_keys key entries=""
    stack_keys=$(aws_cmd cloudformation describe-stacks --stack-name "$stack_name" --region "$AWS_REGION" \
        --query 'Stacks[0].Parameters[].ParameterKey' --output text 2>/dev/null) || return 1
    template_keys=$(aws_cmd cloudformation validate-template --template-body "file://$template_file" \
        --region "$AWS_REGION" --query 'Parameters[].ParameterKey' --output text 2>/dev/null) || return 1
    template_keys=" $(printf '%s' "$template_keys" | tr '\t\n' '  ') "
    for key in $stack_keys; do
        case "$key" in
            Sso*) continue ;;
        esac
        case "$template_keys" in
            *" $key "*) entries="$entries$(cfn_previous_parameter "$key")" ;;
        esac
    done
    printf '%s' "$entries"
}

# --sso-only: apply the SSO settings to a deployed stack. Only the core stack is
# updated, every non-SSO parameter keeps its value, and Phase 11 then regenerates,
# builds and uploads the UI. Phases 3 to 10, 12 and 13 do not run.
run_sso_only() {
    local core_stack="${STACK_PREFIX}-infrastructure-core"
    local core_template_file="${PROJECT_ROOT}/cloudformation/infrastructure-core.yml"
    local stack_status stack_unique_id keep_parameters ui_url

    print_status "=========================================="
    print_status "SSO SETTINGS UPDATE: $core_stack"
    print_status "=========================================="
    echo ""

    stack_status=$(get_stack_status "$core_stack")
    case "$stack_status" in
        CREATE_COMPLETE|UPDATE_COMPLETE|UPDATE_ROLLBACK_COMPLETE|IMPORT_COMPLETE)
            ;;
        DOES_NOT_EXIST)
            print_error "--sso-only needs the deployed core stack $core_stack in $AWS_REGION. Run a full deploy first."
            exit 1
            ;;
        *)
            print_error "--sso-only needs $core_stack in a completed state, and it is $stack_status."
            exit 1
            ;;
    esac

    # The stack's own UniqueId names the hosted UI domain and the UI config, so it wins
    # over the .unique-id file.
    stack_unique_id=$(aws_cmd cloudformation describe-stacks --stack-name "$core_stack" --region "$AWS_REGION" \
        --query "Stacks[0].Parameters[?ParameterKey=='UniqueId'].ParameterValue" --output text 2>/dev/null || echo "")
    if [ -z "$stack_unique_id" ] || [ "$stack_unique_id" = "None" ]; then
        print_error "Could not read the UniqueId parameter of $core_stack"
        exit 1
    fi
    if [ -n "$UNIQUE_ID" ] && [ "$UNIQUE_ID" != "$stack_unique_id" ]; then
        print_error "--unique-id $UNIQUE_ID does not match $core_stack, which was deployed with $stack_unique_id"
        exit 1
    fi
    UNIQUE_ID="$stack_unique_id"
    print_status "Stack prefix: $STACK_PREFIX, unique ID: $UNIQUE_ID, region: $AWS_REGION"

    prepare_sso_parameters "$core_stack"

    if ! keep_parameters=$(previous_non_sso_parameters "$core_stack" "$core_template_file"); then
        print_error "Could not read the parameters of $core_stack or of $core_template_file"
        exit 1
    fi

    if [ "$INTERACTIVE_MODE" = true ]; then
        printf "Update %s and rebuild the UI? (y/N): " "$core_stack"
        read -r response
        if [[ ! "$response" =~ ^[Yy]$ ]]; then
            print_status "SSO settings update cancelled"
            exit 0
        fi
    fi

    if ! deploy_stack "$core_stack" "$core_template_file" "--parameters${keep_parameters}${SSO_STACK_PARAMETERS}"; then
        print_error "Core infrastructure update failed"
        exit 1
    fi
    print_sso_setup

    # Phase 11 writes the stack's SSO outputs into aws-config.json and ships the UI.
    ensure_global_configuration
    generate_ui_config

    echo ""
    print_success "SSO settings applied and the UI rebuilt"
    ui_url=$(get_stack_output "$core_stack" "UIUrl")
    if [ -n "$ui_url" ] && [ "$ui_url" != "None" ]; then
        print_status "  Demo URL: $ui_url"
    fi
}

# Function to deploy infrastructure
deploy_infrastructure() {
    print_step "Step 2: Deploying infrastructure..."
    
    prompt_for_demo_email

    # Settle the SSO parameters first, so that a missing client secret stops the run
    # before any bucket, package or stack is touched.
    prepare_sso_parameters "${STACK_PREFIX}-infrastructure-core"
    
    # First, package and upload Lambda functions before infrastructure deployment
    print_status "Packaging and uploading Lambda functions..."
    
    # Create a temporary S3 bucket name for Lambda deployment
    local lambda_bucket="${STACK_PREFIX}-lambda-deploy-${UNIQUE_ID}"
    
    # Create the Lambda deployment bucket if it doesn't exist
    print_status "Creating Lambda deployment bucket: $lambda_bucket"
    if aws_cmd s3api head-bucket --bucket "$lambda_bucket" --region "$AWS_REGION" 2>/dev/null; then
        print_status "Lambda deployment bucket already exists: $lambda_bucket"
    else
        # Bucket doesn't exist (or no access), try to create it
        local create_err=""
        local bucket_created=false
        if [ "$AWS_REGION" = "us-east-1" ]; then
            create_err=$(aws_cmd s3api create-bucket --bucket "$lambda_bucket" --region "$AWS_REGION" 2>&1) && bucket_created=true
        else
            create_err=$(aws_cmd s3api create-bucket --bucket "$lambda_bucket" --region "$AWS_REGION" \
                --create-bucket-configuration LocationConstraint="$AWS_REGION" 2>&1) && bucket_created=true
        fi

        # Already owning the bucket is success. The head-bucket above answers 403
        # rather than 404 when the caller cannot list it, so an existing bucket can
        # send us down this path.
        if [ "$bucket_created" = false ] && printf '%s' "$create_err" | grep -q "BucketAlreadyOwnedByYou"; then
            print_status "Lambda deployment bucket already owned by this account: $lambda_bucket"
            bucket_created=true
        fi

        # If creation failed (e.g. OperationAborted after recent deletion), try with a suffix
        if [ "$bucket_created" = false ]; then
            print_warning "Could not create bucket '$lambda_bucket': $create_err"
            print_warning "Trying alternate bucket name with timestamp suffix..."
            local ts_suffix=$(date +%s | tail -c 7)
            lambda_bucket="${STACK_PREFIX}-lambda-deploy-${UNIQUE_ID}-${ts_suffix}"
            print_status "Trying alternate bucket: $lambda_bucket"

            if [ "$AWS_REGION" = "us-east-1" ]; then
                create_err=$(aws_cmd s3api create-bucket --bucket "$lambda_bucket" --region "$AWS_REGION" 2>&1) && bucket_created=true
            else
                create_err=$(aws_cmd s3api create-bucket --bucket "$lambda_bucket" --region "$AWS_REGION" \
                    --create-bucket-configuration LocationConstraint="$AWS_REGION" 2>&1) && bucket_created=true
            fi
        fi

        # A create that reports success is authoritative: the bucket exists. Only a
        # failed create is fatal here.
        if [ "$bucket_created" = false ]; then
            print_error "Failed to create Lambda deployment bucket: $lambda_bucket"
            print_error "AWS error: $create_err"
            exit 1
        fi

        # Confirm visibility, but do not fail the deploy on this probe alone. A
        # head-bucket issued immediately after create can 404 while the bucket
        # propagates, and it answers 403 rather than 404 when the caller cannot
        # list it — either would abort a deploy whose bucket was created fine.
        local head_attempts=0
        local bucket_visible=false
        while [ $head_attempts -lt 5 ]; do
            if aws_cmd s3api head-bucket --bucket "$lambda_bucket" --region "$AWS_REGION" 2>/dev/null; then
                bucket_visible=true
                break
            fi
            head_attempts=$((head_attempts + 1))
            sleep 2
        done

        if [ "$bucket_visible" = true ]; then
            print_success "Created Lambda deployment bucket: $lambda_bucket"
        else
            print_warning "Created bucket '$lambda_bucket' but head-bucket did not confirm it after ${head_attempts} attempt(s)."
            print_warning "Continuing — the create call succeeded. A later upload will surface a real problem."
        fi
    fi
    
    # Package and upload async image processor
    local package_script="${SCRIPT_DIR}/package-lambda.sh"
    if [ ! -f "$package_script" ]; then
        print_error "Lambda packaging script not found: $package_script"
        exit 1
    fi
    
    # Package and upload all Lambda functions
    local lambda_functions=(
        "async-image-processor:async_image_processor.py"
        "create-demo-user:create_demo_user.py"
        "creative-image-generator:creative_image_generator.py"
        "a4a-mcp-handler:a4a_mcp_handler.py"
    )
    
    for lambda_func in "${lambda_functions[@]}"; do
        IFS=':' read -r func_name python_file <<< "$lambda_func"
        
        print_status "Packaging $func_name Lambda..."
        local lambda_args="$func_name $python_file $lambda_bucket $STACK_PREFIX $UNIQUE_ID"
        
        if [ -n "$AWS_PROFILE" ]; then
            lambda_args="$lambda_args $AWS_PROFILE"
        else
            lambda_args="$lambda_args default"
        fi
        
        lambda_args="$lambda_args $AWS_REGION"
        
        if ! "$package_script" $lambda_args; then
            print_error "Failed to package and upload $func_name Lambda"
            exit 1
        fi
    done
    
    print_success "✅ All Lambda functions packaged and uploaded successfully"
    
    # Deploy core infrastructure first
    print_status "Deploying core infrastructure (S3, OpenSearch, Cognito)..."
    local infrastructure_core_stack="${STACK_PREFIX}-infrastructure-core"
    local core_template_file="${PROJECT_ROOT}/cloudformation/infrastructure-core.yml"
    
    if [ ! -f "$core_template_file" ]; then
        print_error "Core infrastructure template not found: $core_template_file"
        exit 1
    fi
    
    local core_parameters="--parameters ParameterKey=StackPrefix,ParameterValue=$STACK_PREFIX ParameterKey=UniqueId,ParameterValue=$UNIQUE_ID ParameterKey=DemoUserEmail,ParameterValue=$DEMO_USER_EMAIL"
    
    # Add Lambda S3 parameters for core stack
    core_parameters="$core_parameters ParameterKey=AsyncImageProcessorS3Bucket,ParameterValue=$lambda_bucket"
    core_parameters="$core_parameters ParameterKey=CreateDemoUserS3Key,ParameterValue=lambda/create-demo-user.zip"
    # SSO parameters from prepare_sso_parameters, already quoted for deploy_stack's eval
    core_parameters="$core_parameters$SSO_STACK_PARAMETERS"
    
    if ! deploy_stack "$infrastructure_core_stack" "$core_template_file" "$core_parameters"; then
        print_error "Core infrastructure deployment failed"
        exit 1
    fi
    
    print_success "✅ Core infrastructure deployed successfully"
    print_sso_setup
    
    # Deploy services infrastructure second
    print_status "Deploying services infrastructure (Lambda, DynamoDB)..."
    local infrastructure_services_stack="${STACK_PREFIX}-infrastructure-services"
    local services_template_file="${PROJECT_ROOT}/cloudformation/infrastructure-services.yml"
    
    if [ ! -f "$services_template_file" ]; then
        print_error "Services infrastructure template not found: $services_template_file"
        exit 1
    fi
    
    local services_parameters="--parameters ParameterKey=StackPrefix,ParameterValue=$STACK_PREFIX ParameterKey=UniqueId,ParameterValue=$UNIQUE_ID"
    
    # Add Lambda S3 parameters for services stack
    services_parameters="$services_parameters ParameterKey=AsyncImageProcessorS3Bucket,ParameterValue=$lambda_bucket"
    services_parameters="$services_parameters ParameterKey=AsyncImageProcessorS3Key,ParameterValue=lambda/async-image-processor.zip"
    # A4A MCP handler — target behind the optional Quick MCP Gateway (Phase 13).
    # Deployed with every stack; inert until Phase 13 wires it to a runtime and puts a
    # gateway in front of it.
    services_parameters="$services_parameters ParameterKey=A4AMCPHandlerS3Bucket,ParameterValue=$lambda_bucket"
    services_parameters="$services_parameters ParameterKey=A4AMCPHandlerS3Key,ParameterValue=lambda/a4a-mcp-handler.zip"
    # services_parameters="$services_parameters ParameterKey=VisualizationsLambdaS3Key,ParameterValue=lambda/visualizations-action-group.zip"
    
    if [ -n "$IMAGE_GENERATION_MODEL" ]; then
        services_parameters="$services_parameters ParameterKey=ImageGenerationModel,ParameterValue=$IMAGE_GENERATION_MODEL"
    fi
    
    if ! deploy_stack "$infrastructure_services_stack" "$services_template_file" "$services_parameters"; then
        print_error "Services infrastructure deployment failed"
        exit 1
    fi
    
    print_success "✅ Services infrastructure deployed successfully"
    
    # Get and display demo user credentials
    print_status "Retrieving demo user credentials..."
    local demo_user_password=$(get_stack_output "$infrastructure_core_stack" "DemoUserPassword")
    local user_pool_id=$(get_stack_output "$infrastructure_core_stack" "UserPoolId")
    
    if [ -n "$demo_user_password" ] && [ "$demo_user_password" != "None" ]; then
        echo ""
        print_success "🔐 Demo User Credentials:"
        print_success "   Email: $DEMO_USER_EMAIL"
        print_success "   Temporary Password: $demo_user_password"
        print_warning "   ⚠️  This password must be changed on first login"
        if [ -n "$user_pool_id" ] && [ "$user_pool_id" != "None" ]; then
            print_status "   User Pool ID: $user_pool_id"
        fi
        echo ""
    else
        print_warning "⚠️  Could not retrieve demo user password from core infrastructure stack"
    fi
    
    # Package and deploy Lambda functions
}

# Function to copy tab configurations to S3 creatives bucket
copy_tab_configurations_to_s3() {
    print_status "Copying tab configurations to S3 creatives bucket..."
    
    local infrastructure_services_stack="${STACK_PREFIX}-infrastructure-services"
    local creatives_bucket=$(get_stack_output "$infrastructure_services_stack" "GeneratedContentBucketName")
    
    if [ -z "$creatives_bucket" ] || [ "$creatives_bucket" = "None" ]; then
        print_warning "Creatives bucket not found, skipping tab configurations copy"
        return 0
    fi
    
    # Check if source file exists
    local source_file="${PROJECT_ROOT}/synthetic_data/configs/tab-configurations.json"
    if [ ! -f "$source_file" ]; then
        print_warning "Source tab-configurations.json not found: $source_file"
        return 0
    fi
    
    print_status "Copying tab-configurations.json to S3 bucket: $creatives_bucket"
    
    # Copy the file to S3 under configurations folder
    if aws_cmd s3 cp "$source_file" "s3://$creatives_bucket/configurations/tab-configurations.json" --region "$AWS_REGION"; then
        print_success "✅ Tab configurations copied to S3 successfully"
        
        # Verify the file was uploaded
        if aws_cmd s3 ls "s3://$creatives_bucket/configurations/tab-configurations.json" --region "$AWS_REGION" > /dev/null; then
            print_status "✅ Verified: tab-configurations.json is available in S3"
        else
            print_warning "⚠️  Could not verify file upload"
        fi
    else
        print_error "❌ Failed to copy tab configurations to S3"
        return 1
    fi
    
    return 0
}

# Function to deploy Lambda functions
deploy_lambda_functions() {
    print_step "Step 3: Deploying Lambda functions..."
    
    local infrastructure_core_stack="${STACK_PREFIX}-infrastructure-core"
    local data_bucket=$(get_stack_output "$infrastructure_core_stack" "SyntheticDataBucketName")
    
    if [ -z "$data_bucket" ] || [ "$data_bucket" = "None" ]; then
        print_warning "Could not retrieve data bucket name, skipping Lambda deployment"
        return 0
    fi
    
    print_status "Using S3 bucket for Lambda deployment: $data_bucket"
    
    # Package and deploy async image processor
    local package_script="${SCRIPT_DIR}/package-lambda.sh"
    
    if [ -f "$package_script" ]; then
        print_status "Packaging and deploying async image processor Lambda..."
        
        local lambda_args="async-image-processor async_image_processor.py $data_bucket $STACK_PREFIX $UNIQUE_ID"
        
        if [ -n "$AWS_PROFILE" ]; then
            lambda_args="$lambda_args $AWS_PROFILE"
        else
            lambda_args="$lambda_args default"
        fi
        
        lambda_args="$lambda_args $AWS_REGION"
        
        if "$package_script" $lambda_args; then
            print_success "✅ Lambda functions deployed successfully"
        else
            print_warning "⚠️  Lambda deployment failed, but continuing with infrastructure deployment"
        fi
    else
        print_warning "Lambda packaging script not found, skipping Lambda deployment"
    fi
}

# Function to verify knowledge base IDs can be resolved at DynamoDB upload time.
# KB ID resolution now happens in upload_agent_configs_to_dynamodb.py using the
# naming pattern <stack-prefix>-<value>-<unique-id> to look up real KB IDs via
# the Bedrock API. This avoids mutating the local global_configuration.json file.
# Generate global_configuration.json from the template when it is absent.
#
# The resolved config is a build artifact, not a source file: it is gitignored, and
# a clean checkout does not have it. Several steps read it directly — the DynamoDB
# upload (Step 7), the AAMP wiring (Step 8), and the UI config copy (Step 11) — so
# without this a fresh clone fails partway through with a bare "No such file".
#
# Regenerating an existing file is deliberately avoided: it holds live values that
# wire_aamp_agents.py and UI edits write back, and overwriting it would discard them.
# Re-declare the external-agent connections the config already holds, in both the
# local source file and the live DynamoDB item.
#
# Any step that publishes or rewrites the configuration must call this, because an
# `external_agent_configs` entry alone is invisible to the UI: collaborators come
# from `tool_agent_names` and bubble colours from `configured_colors`. Wiring an
# external agent without declaring it there produced a deployment where the agent
# answered but appeared unconnected and rendered grey.
#
# Idempotent and offline-safe: no ARNs, no credentials, no template. A deployment
# with no external agents wired prints "already declared" and changes nothing.
ensure_external_agent_connections_declared() {
    local agent_config_dir="${PROJECT_ROOT}/agentcore/deployment/agent"
    local config_file="${agent_config_dir}/global_configuration.json"

    if [ ! -f "$config_file" ]; then
        return 0
    fi

    setup_python_environment

    local repair_cmd="$PYTHON_CMD ${SCRIPT_DIR}/wire_aamp_agents.py --repair-only \
        --template ${agent_config_dir}/global_configuration.template.json \
        --config ${config_file} \
        --region $AWS_REGION"

    local infrastructure_services_stack="${STACK_PREFIX}-infrastructure-services"
    local config_table
    config_table=$(get_stack_output "$infrastructure_services_stack" "AgentConfigTableName")
    if [ -n "$config_table" ] && [ "$config_table" != "None" ]; then
        repair_cmd="$repair_cmd --dynamodb-table $config_table"
    else
        repair_cmd="$repair_cmd --skip-dynamodb"
    fi
    if [ -n "$AWS_PROFILE" ]; then
        repair_cmd="$repair_cmd --profile $AWS_PROFILE"
    fi

    print_status "Verifying external-agent connections are declared for the UI..."
    if eval "$repair_cmd"; then
        return 0
    fi
    # Never fail the deploy over this: the connection still works at runtime, it
    # just may not be visible in the UI.
    print_warning "⚠️  Could not verify external-agent connections (continuing)"
    return 0
}

ensure_global_configuration() {
    local config_dir="${PROJECT_ROOT}/agentcore/deployment/agent"
    local resolved="${config_dir}/global_configuration.json"
    local template="${config_dir}/global_configuration.template.json"

    if [ -f "$resolved" ]; then
        # The resolved file is deliberately kept as-is (see above), but that means a
        # colour added to the template for a new agent never reaches a deployment that
        # already has this file — the agent renders in the default grey forever.
        # Backfill only the MISSING configured_colors keys: presentation-only, keyed by
        # agent name, never overwriting an existing entry, so no live value is lost.
        if [ -f "$template" ]; then
            setup_python_environment
            $PYTHON_CMD "${SCRIPT_DIR}/resolve_config.py" \
                --stack-prefix "$STACK_PREFIX" --unique-id "$UNIQUE_ID" \
                --region "$AWS_REGION" --config-dir "$config_dir" \
                --backfill-colors-only || \
                print_warning "   ⚠️  Could not backfill agent colours (continuing)."
        fi
        return 0
    fi

    print_status "global_configuration.json not found — generating it from the template..."

    if [ ! -f "$template" ]; then
        print_error "❌ Neither the resolved config nor the template exists:"
        print_error "   $resolved"
        print_error "   $template"
        return 1
    fi

    setup_python_environment

    # --allow-unresolved: the AAMP runtime ARNs only exist once the optional AAMP
    # phase has run. Leave those endpoints empty rather than refusing to write.
    local resolve_cmd="$PYTHON_CMD ${SCRIPT_DIR}/resolve_config.py"
    resolve_cmd="$resolve_cmd --stack-prefix $STACK_PREFIX"
    resolve_cmd="$resolve_cmd --unique-id $UNIQUE_ID"
    resolve_cmd="$resolve_cmd --region $AWS_REGION"
    resolve_cmd="$resolve_cmd --config-dir $config_dir"
    resolve_cmd="$resolve_cmd --allow-unresolved"

    if ! eval "$resolve_cmd"; then
        print_error "❌ Could not generate global_configuration.json from the template"
        return 1
    fi

    if [ ! -f "$resolved" ]; then
        print_error "❌ resolve_config.py reported success but $resolved is still missing"
        return 1
    fi

    print_success "✅ Generated global_configuration.json from the template"
    return 0
}

patch_global_config_kb_ids() {
    print_status "Knowledge base ID resolution will happen at DynamoDB upload time (Step 7)..."
    print_status "  KB naming pattern: ${STACK_PREFIX}-<kb-name>-${UNIQUE_ID}"
    print_status "  The local global_configuration.json will NOT be modified."
    
    local kb_ids_file="${PROJECT_ROOT}/.kb-ids-${STACK_PREFIX}-${UNIQUE_ID}.json"
    
    if [ -f "$kb_ids_file" ]; then
        print_status "  KB IDs file found: $kb_ids_file (will be used as fallback)"
    else
        print_status "  KB IDs will be resolved via Bedrock API at upload time."
    fi
    
    print_success "✅ KB ID resolution deferred to DynamoDB upload step"
    return 0
}

# Function to upload agent configuration folders to S3
# This is a separate step so it can run independently of knowledge base deployment
# These configs are needed by AgentCore agents for instructions and visualizations
upload_agent_configurations() {
    print_step "Step 6: Uploading agent configuration folders to S3..."
    
    local infrastructure_core_stack="${STACK_PREFIX}-infrastructure-core"
    local data_bucket=$(get_stack_output "$infrastructure_core_stack" "SyntheticDataBucketName")
    
    if [ -z "$data_bucket" ] || [ "$data_bucket" = "None" ]; then
        print_error "Could not retrieve data bucket name from infrastructure stack"
        print_error "Please ensure infrastructure deployment (Step 2) completed successfully"
        return 1
    fi
    
    print_status "Target S3 bucket: $data_bucket"
    print_status "Uploading agent configuration folders to S3 under 'configs' folder..."
    print_status "These configurations are used by AgentCore agents for:"
    print_status "  - agent_cards: Agent metadata and descriptions"
    print_status "  - agent-instructions-library: Agent system prompts and instructions"
    print_status "  - agent-visualizations-library: Visualization templates for agent responses"
    print_status "  - global_configuration.json: Global agent configuration file"
    
    local agent_config_base="${PROJECT_ROOT}/agentcore/deployment/agent"
    local config_folders=("agent_cards" "agent-instructions-library" "agent-visualizations-library")
    local config_files=("global_configuration.json")
    local upload_success=true
    
    # Upload directories
    for config_folder in "${config_folders[@]}"; do
        local source_dir="${agent_config_base}/${config_folder}"
        
        if [ -d "$source_dir" ]; then
            print_status "Uploading ${config_folder} to s3://${data_bucket}/configs/${config_folder}/..."
            
            local sync_cmd="aws s3 sync \"$source_dir\" \"s3://$data_bucket/configs/${config_folder}/\" --region $AWS_REGION"
            
            if [ -n "$AWS_PROFILE" ]; then
                sync_cmd="$sync_cmd --profile $AWS_PROFILE"
            fi
            
            if eval "$sync_cmd"; then
                print_success "✅ ${config_folder} uploaded successfully"
            else
                print_warning "⚠️  Failed to upload ${config_folder}"
                upload_success=false
            fi
        else
            print_warning "⚠️  Config folder not found: ${source_dir}, skipping"
        fi
    done
    
    # Upload individual files
    for config_file in "${config_files[@]}"; do
        local source_file="${agent_config_base}/${config_file}"
        
        if [ -f "$source_file" ]; then
            print_status "Uploading ${config_file} to s3://${data_bucket}/configs/${config_file}..."
            
            local cp_cmd="aws s3 cp \"$source_file\" \"s3://$data_bucket/configs/${config_file}\" --region $AWS_REGION"
            
            if [ -n "$AWS_PROFILE" ]; then
                cp_cmd="$cp_cmd --profile $AWS_PROFILE"
            fi
            
            if eval "$cp_cmd"; then
                print_success "✅ ${config_file} uploaded successfully"
            else
                print_warning "⚠️  Failed to upload ${config_file}"
                upload_success=false
            fi
        else
            print_warning "⚠️  Config file not found: ${source_file}, skipping"
        fi
    done
    
    if [ "$upload_success" = true ]; then
        print_success "✅ All agent configuration folders uploaded to S3 successfully"
        print_status "AgentCore agents will load these configs from: s3://${data_bucket}/configs/"
    else
        print_warning "⚠️  Some agent configuration folders failed to upload"
        print_warning "AgentCore agents may fall back to local filesystem configs"
    fi
    
    return 0
}

# Function to upload agent configurations to DynamoDB for faster agent creation
# This is called after S3 upload and provides faster access for frequently used configs
upload_agent_configurations_to_dynamodb() {
    print_step "Step 7: Uploading agent configurations to DynamoDB (for faster access)..."
    
    local infrastructure_services_stack="${STACK_PREFIX}-infrastructure-services"
    local config_table=$(get_stack_output "$infrastructure_services_stack" "AgentConfigTableName")
    
    if [ -z "$config_table" ] || [ "$config_table" = "None" ]; then
        print_warning "⚠️  DynamoDB AgentConfigTable not found - skipping DynamoDB upload"
        print_warning "   AgentCore agents will load configs from S3 instead"
        return 0
    fi
    
    print_status "Target DynamoDB table: $config_table"
    print_status "Uploading agent configurations to DynamoDB for faster agent creation..."
    
    # Setup Python environment
    setup_python_environment
    
    # Build the upload command using the new script
    local upload_script="${SCRIPT_DIR}/upload_agent_configs_to_dynamodb.py"
    local agent_config_dir="${PROJECT_ROOT}/agentcore/deployment/agent"
    
    if [ ! -f "$upload_script" ]; then
        print_warning "⚠️  DynamoDB upload script not found: $upload_script"
        print_warning "   AgentCore agents will load configs from S3 instead"
        return 0
    fi
    
    local upload_cmd="$PYTHON_CMD $upload_script --table-name $config_table --region $AWS_REGION --agent-config-dir $agent_config_dir --mode overwrite --stack-prefix $STACK_PREFIX --unique-id $UNIQUE_ID"
    
    # Add AWS profile if specified
    if [ -n "$AWS_PROFILE" ]; then
        upload_cmd="$upload_cmd --profile $AWS_PROFILE"
    fi
    
    print_status "Running: $upload_cmd"
    
    if eval "$upload_cmd"; then
        print_success "✅ Agent configurations uploaded to DynamoDB successfully"
        print_status "AgentCore agents will load configs from DynamoDB (fastest) with S3 fallback"
    else
        print_warning "⚠️  Failed to upload configurations to DynamoDB"
        print_warning "   AgentCore agents will load configs from S3 instead"
    fi
    
    return 0
}

# Function to upload tab configurations to DynamoDB for runtime access
# Called after agent config upload. Uses --force so edits to
# synthetic_data/configs/tab-configurations.json actually overwrite the live
# TAB_CONFIG on redeploy (the item is deploy-owned; the UI writes scenario
# edits to S3, not to this DynamoDB item, so forcing does not clobber UI edits).
upload_tab_configurations_to_dynamodb() {
    print_status "Uploading tab configurations to DynamoDB..."
    
    local infrastructure_services_stack="${STACK_PREFIX}-infrastructure-services"
    local config_table=$(get_stack_output "$infrastructure_services_stack" "AgentConfigTableName")
    
    if [ -z "$config_table" ] || [ "$config_table" = "None" ]; then
        print_warning "⚠️  DynamoDB AgentConfigTable not found - skipping tab config upload"
        return 0
    fi
    
    # Setup Python environment
    setup_python_environment
    
    local upload_script="${SCRIPT_DIR}/upload_tab_configs_to_dynamodb.py"
    
    if [ ! -f "$upload_script" ]; then
        print_warning "⚠️  Tab config upload script not found: $upload_script"
        return 0
    fi
    
    local upload_cmd="$PYTHON_CMD $upload_script --table-name $config_table --region $AWS_REGION --force"
    
    if [ -n "$AWS_PROFILE" ]; then
        upload_cmd="$upload_cmd --profile $AWS_PROFILE"
    fi
    
    if eval "$upload_cmd"; then
        print_success "✅ Tab configurations uploaded to DynamoDB successfully"
    else
        print_warning "⚠️  Failed to upload tab configurations to DynamoDB - continuing deployment"
    fi
    
    return 0
}

# Function to deploy knowledge bases using organized data structure
deploy_knowledge_bases() {
    print_step "Step 4: Deploying knowledge bases with organized data sources..."
    
    local infrastructure_core_stack="${STACK_PREFIX}-infrastructure-core"
    local data_bucket=$(get_stack_output "$infrastructure_core_stack" "SyntheticDataBucketName")
    local opensearch_collection_arn=$(get_stack_output "$infrastructure_core_stack" "OpenSearchCollectionArn")
    local opensearch_collection_endpoint=$(get_stack_output "$infrastructure_core_stack" "OpenSearchCollectionEndpoint")
    local bedrock_role_arn=$(get_stack_output "$infrastructure_core_stack" "BedrockExecutionRoleArn")
    local embedding_model="amazon.titan-embed-text-v2:0"
    
    if [ -z "$data_bucket" ] || [ -z "$opensearch_collection_arn" ] || [ -z "$opensearch_collection_endpoint" ] || [ -z "$bedrock_role_arn" ]; then
        local missing_outputs=""
        [ -z "$data_bucket" ] && missing_outputs="$missing_outputs SyntheticDataBucketName"
        [ -z "$opensearch_collection_arn" ] && missing_outputs="$missing_outputs OpenSearchCollectionArn"
        [ -z "$opensearch_collection_endpoint" ] && missing_outputs="$missing_outputs OpenSearchCollectionEndpoint"
        [ -z "$bedrock_role_arn" ] && missing_outputs="$missing_outputs BedrockExecutionRoleArn"
        print_error "Could not read outputs from stack '$infrastructure_core_stack' in $AWS_REGION:$missing_outputs"
        print_error "Check that --stack-prefix ($STACK_PREFIX) matches the prefix the infrastructure was deployed with."
        exit 1
    fi
    
    print_status "Data bucket: $data_bucket"
    print_status "OpenSearch collection: $opensearch_collection_arn"
    print_status "OpenSearch endpoint: $opensearch_collection_endpoint"
    print_status "Bedrock role: $bedrock_role_arn"
    
    # Upload synthetic data files to S3 bucket
    print_status "Uploading synthetic data files to S3 bucket..."
    
    local synthetic_data_dir="${PROJECT_ROOT}/synthetic_data"
    
    if [ ! -d "$synthetic_data_dir" ]; then
        print_error "Synthetic data directory not found: $synthetic_data_dir"
        exit 1
    fi
    
    # Upload all synthetic data files to S3
    local aws_cmd="aws s3 sync \"$synthetic_data_dir\" \"s3://$data_bucket/\" --region $AWS_REGION"
    
    if [ -n "$AWS_PROFILE" ]; then
        aws_cmd="$aws_cmd --profile $AWS_PROFILE"
    fi
    
    print_status "Running: $aws_cmd"
    
    if eval "$aws_cmd"; then
        print_success "✅ Synthetic data files uploaded successfully"
        
        # List uploaded files for verification
        print_status "Verifying uploaded files..."
        local list_cmd="aws s3 ls \"s3://$data_bucket/\" --recursive --region $AWS_REGION"
        
        if [ -n "$AWS_PROFILE" ]; then
            list_cmd="$list_cmd --profile $AWS_PROFILE"
        fi
        
        print_status "Sample uploaded files:"
        eval "$list_cmd" 2>/dev/null | head -10 || true
    else
        print_error "❌ Failed to upload synthetic data files"
        exit 1
    fi
    
    # Read knowledge bases configuration with organized data sources
    local kb_config_file="${PROJECT_ROOT}/cloudformation/generic-configs/knowledgebases/knowledgebases-with-datasources.json"
    
    if [ ! -f "$kb_config_file" ]; then
        print_error "Knowledge bases configuration not found: $kb_config_file"
        exit 1
    fi
    
    # First, create all OpenSearch indexes at once
    print_status "Creating OpenSearch vector indexes..."
    
    # Extract collection ID from ARN (format: arn:aws:aoss:region:account:collection/collection-id)
    local collection_id=$(echo "$opensearch_collection_arn" | sed 's|.*/||')
    
    # Extract index names from knowledge base configuration
    print_status "Extracting index names from knowledge base configuration..."
    setup_python_environment
    local index_names=$($PYTHON_CMD -c "
import json
with open('${kb_config_file}', 'r') as f:
    kb_configs = json.load(f)
index_names = [kb['index_name'] for kb in kb_configs]
print(' '.join(index_names))
")
    
    print_status "Index names to create: $index_names"
    
    # Call the Python vector index creation script with the extracted index names
    local index_script="${SCRIPT_DIR}/create_vector_indices.py"
    local index_cmd="$PYTHON_CMD $index_script --collection-id $collection_id --region $AWS_REGION --action create --indexes $index_names"
    
    if [ -n "$AWS_PROFILE" ]; then
        index_cmd="$index_cmd --profile $AWS_PROFILE"
    fi
    
    print_status "Running: $index_cmd"
    
    if eval "$index_cmd"; then
        print_success "✅ OpenSearch vector indexes created successfully"
    else
        print_warning "⚠️  OpenSearch index creation had issues, but continuing (Bedrock will auto-create indexes if needed)"
    fi
    
    # Check for existing knowledge bases before deployment
    print_status "Checking for existing knowledge bases..."
    
    # Setup Python environment for deployment operations
    setup_python_environment
    
    # Deploy knowledge bases and data sources using organized structure
    "$VENV_PATH/bin/python" << EOF
import json
import subprocess
import sys
import os
def handle_rollback_complete(stack_name, region, profile):
    """Handle stacks in ROLLBACK_COMPLETE state by deleting them"""
    # Check if stack exists and get its status
    check_cmd = ["aws", "cloudformation", "describe-stacks", "--stack-name", stack_name, "--region", region]
    if profile:
        check_cmd.extend(["--profile", profile])
    
    check_result = subprocess.run(check_cmd, capture_output=True, text=True)
    if check_result.returncode == 0:
        # Stack exists, check its status
        status_cmd = [
            "aws", "cloudformation", "describe-stacks",
            "--stack-name", stack_name,
            "--query", "Stacks[0].StackStatus",
            "--output", "text",
            "--region", region
        ]
        if profile:
            status_cmd.extend(["--profile", profile])
        
        status_result = subprocess.run(status_cmd, capture_output=True, text=True)
        if status_result.returncode == 0:
            stack_status = status_result.stdout.strip()
            
            if stack_status == "ROLLBACK_COMPLETE":
                print(f"  Stack {stack_name} is in ROLLBACK_COMPLETE state, deleting before recreation...")
                
                # Delete the stack
                delete_cmd = ["aws", "cloudformation", "delete-stack", "--stack-name", stack_name, "--region", region]
                if profile:
                    delete_cmd.extend(["--profile", profile])
                
                delete_result = subprocess.run(delete_cmd, capture_output=True, text=True)
                if delete_result.returncode != 0:
                    print(f"  Error deleting stack {stack_name}: {delete_result.stderr}")
                    return False
                
                # Wait for deletion to complete
                print(f"  Waiting for stack deletion to complete...")
                wait_cmd = ["aws", "cloudformation", "wait", "stack-delete-complete", "--stack-name", stack_name, "--region", region]
                if profile:
                    wait_cmd.extend(["--profile", profile])
                
                wait_result = subprocess.run(wait_cmd, capture_output=True, text=True)
                if wait_result.returncode != 0:
                    print(f"  Error waiting for stack deletion: {wait_result.stderr}")
                    return False
                
                print(f"  ✅ Stack {stack_name} deleted successfully")
                return True
    
    return True
def deploy_knowledge_base(kb_name, kb_description, index_name, stack_prefix, unique_id, opensearch_arn, bedrock_role_arn, embedding_model, region, profile):
    """Deploy a single knowledge base"""
    print(f"Deploying Knowledge Base: {kb_name}")
    
    kb_stack_name = f"{stack_prefix}-{kb_name.lower()}-kb"
    kb_template = "cloudformation/create-single-knowledge-base.yml"
    
    # Check if stack already exists
    check_cmd = ["aws", "cloudformation", "describe-stacks", "--stack-name", kb_stack_name, "--region", region]
    if profile:
        check_cmd.extend(["--profile", profile])
    
    check_result = subprocess.run(check_cmd, capture_output=True, text=True)
    if check_result.returncode == 0:
        # Stack exists, check its status
        status_cmd = [
            "aws", "cloudformation", "describe-stacks",
            "--stack-name", kb_stack_name,
            "--query", "Stacks[0].StackStatus",
            "--output", "text",
            "--region", region
        ]
        if profile:
            status_cmd.extend(["--profile", profile])
        
        status_result = subprocess.run(status_cmd, capture_output=True, text=True)
        if status_result.returncode == 0:
            stack_status = status_result.stdout.strip()
            print(f"  Knowledge Base stack {kb_stack_name} exists with status: {stack_status}")
            
            if stack_status in ["ROLLBACK_COMPLETE", "DELETE_FAILED"]:
                print(f"  Stack {kb_stack_name} is in {stack_status} state, deleting before recreation...")
                
                # Delete the stack with force delete if needed
                delete_cmd = ["aws", "cloudformation", "delete-stack", "--stack-name", kb_stack_name, "--region", region]
                if stack_status == "DELETE_FAILED":
                    delete_cmd.extend(["--deletion-mode", "FORCE_DELETE_STACK"])
                    print(f"  Using FORCE_DELETE_STACK mode for DELETE_FAILED stack")
                if profile:
                    delete_cmd.extend(["--profile", profile])
                
                delete_result = subprocess.run(delete_cmd, capture_output=True, text=True)
                if delete_result.returncode != 0:
                    print(f"  Error deleting stack {kb_stack_name}: {delete_result.stderr}")
                    return None
                
                # Wait for deletion to complete
                print(f"  Waiting for stack deletion to complete...")
                wait_cmd = ["aws", "cloudformation", "wait", "stack-delete-complete", "--stack-name", kb_stack_name, "--region", region]
                if profile:
                    wait_cmd.extend(["--profile", profile])
                
                wait_result = subprocess.run(wait_cmd, capture_output=True, text=True)
                if wait_result.returncode != 0:
                    print(f"  Error waiting for stack deletion: {wait_result.stderr}")
                    return None
                
                print(f"  ✅ Stack {kb_stack_name} deleted successfully")
    
    cmd = [
        "aws", "cloudformation", "deploy",
        "--template-file", kb_template,
        "--stack-name", kb_stack_name,
        "--parameter-overrides",
        f"StackPrefix={stack_prefix}",
        f"UniqueID={unique_id}",
        f"KnowledgeBaseName={kb_name}",
        f"KnowledgeBaseDescription={kb_description}",
        f"OpenSearchCollectionArn={opensearch_arn}",
        f"VectorIndexName={index_name}",
        f"EmbeddingModelArn=arn:aws:bedrock:{region}::foundation-model/{embedding_model}",
        "--capabilities", "CAPABILITY_NAMED_IAM",
        # An unchanged stack otherwise exits 255, which skipped every data source on a re-run.
        "--no-fail-on-empty-changeset",
        "--region", region
    ]
    
    if profile:
        cmd.extend(["--profile", profile])
    
    result = subprocess.run(cmd, capture_output=True, text=True)
    if result.returncode != 0:
        print(f"Error deploying KB {kb_name}: {result.stderr}")
        return None
    
    # Get KB ID from stack output
    cmd = [
        "aws", "cloudformation", "describe-stacks",
        "--stack-name", kb_stack_name,
        "--query", "Stacks[0].Outputs[?OutputKey=='KnowledgeBaseId'].OutputValue",
        "--output", "text",
        "--region", region
    ]
    
    if profile:
        cmd.extend(["--profile", profile])
    
    result = subprocess.run(cmd, capture_output=True, text=True)
    if result.returncode != 0:
        print(f"Error getting KB ID for {kb_name}: {result.stderr}")
        return None
    
    kb_id = result.stdout.strip()
    print(f"Knowledge Base ID: {kb_id}")
    return kb_id

def deploy_data_source(kb_id, ds_name, ds_description, data_prefix, chunking_tokens, chunking_overlap, kb_name_lower, stack_prefix, unique_id, data_bucket, region, profile):
    """Deploy a single data source"""
    print(f"  Deploying Data Source: {ds_name} for KB: {kb_name_lower}")
    print(f"    Data Prefix: {data_prefix}")
    print(f"    Chunking: {chunking_tokens} tokens, {chunking_overlap}% overlap")
    
    ds_stack_name = f"{stack_prefix}-{kb_name_lower}-{ds_name.lower()}-ds"
    ds_template = "cloudformation/create-data-source.yml"
    
    # Handle ROLLBACK_COMPLETE state
    if not handle_rollback_complete(ds_stack_name, region, profile):
        return False
    
    cmd = [
        "aws", "cloudformation", "deploy",
        "--template-file", ds_template,
        "--stack-name", ds_stack_name,
        "--parameter-overrides",
        f"StackPrefix={stack_prefix}",
        f"UniqueID={unique_id}",
        f"DataSourceName={ds_name}",
        f"DataSourceDescription={ds_description}",
        f"KnowledgeBaseId={kb_id}",
        f"DataBucketName={data_bucket}",
        f"DataPrefix={data_prefix}",
        f"ChunkingMaxTokens={chunking_tokens}",
        f"ChunkingOverlapPercentage={chunking_overlap}",
        "--no-fail-on-empty-changeset",
        "--region", region
    ]
    
    if profile:
        cmd.extend(["--profile", profile])
    
    result = subprocess.run(cmd, capture_output=True, text=True)
    if result.returncode != 0:
        print(f"Error deploying data source {ds_name}: {result.stderr}")
        return False
    
    print(f"  ✅ Data Source {ds_name} deployed successfully")
    return True

# Read the knowledgebases-with-datasources.json configuration
with open('${kb_config_file}', 'r') as f:
    config = json.load(f)

kb_ids = {}

# Deploy each knowledge base and its data sources
for kb_config in config:
    kb_name = kb_config['name']
    kb_description = kb_config['description']
    index_name = kb_config['index_name']
    
    # Deploy knowledge base
    kb_id = deploy_knowledge_base(
        kb_name, 
        kb_description, 
        index_name, 
        '${STACK_PREFIX}', 
        '${UNIQUE_ID}', 
        '${opensearch_collection_arn}', 
        '${bedrock_role_arn}', 
        '${embedding_model}',
        '${AWS_REGION}', 
        '${AWS_PROFILE}'
    )
    
    if kb_id:
        kb_ids[kb_name] = kb_id
        
        # Deploy data sources for this knowledge base
        for ds_config in kb_config['data_sources']:
            ds_name = ds_config['name']
            ds_description = ds_config['description']
            data_prefix = ds_config['data_prefix']
            chunking_tokens = ds_config['chunking_max_tokens']
            chunking_overlap = ds_config['chunking_overlap_percentage']
            
            deploy_data_source(
                kb_id, 
                ds_name, 
                ds_description, 
                data_prefix, 
                chunking_tokens, 
                chunking_overlap, 
                kb_name.lower(), 
                '${STACK_PREFIX}', 
                '${UNIQUE_ID}', 
                '${data_bucket}', 
                '${AWS_REGION}', 
                '${AWS_PROFILE}'
            )
    else:
        print(f"❌ Failed to deploy Knowledge Base: {kb_name}")

print("\\nKnowledge Base IDs:")
for kb_name, kb_id in kb_ids.items():
    print(f"  {kb_name}: {kb_id}")

# Save KB IDs to a file for later use
with open('${PROJECT_ROOT}/.kb-ids-${STACK_PREFIX}-${UNIQUE_ID}.json', 'w') as f:
    json.dump(kb_ids, f, indent=2)

print(f"\\n✅ Knowledge bases deployment configuration complete!")
print(f"📁 Organized data structure from knowledgebases-with-datasources.json processed successfully")

EOF
    
    print_success "✅ Knowledge bases with organized data sources deployed successfully"
}

# Function to sync data sources (start ingestion jobs)
sync_data_sources() {
    print_step "Step 5: Syncing knowledge base data sources..."
    
    #print_status "Waiting 30 seconds for knowledge bases to fully initialize..."
    #sleep 30
    
    print_status "Starting data source ingestion jobs for all knowledge bases..."
    
    # Setup Python environment for ingestion operations
    setup_python_environment
    
    # Use Python to start ingestion jobs with proper delays
    "$VENV_PATH/bin/python" << EOF
import boto3
import time
import json
from botocore.exceptions import ClientError

def sync_knowledge_base_data_sources(stack_prefix, region, profile):
    """Start ingestion jobs for all knowledge bases with the stack prefix"""
    try:
        print(f"DEBUG: stack_prefix='{stack_prefix}', region='{region}', profile='{profile}'")
        
        if profile:
            print(f"DEBUG: Creating boto3 session with profile: {profile}")
            boto3_session = boto3.session.Session(profile_name=profile)
        else:
            print(f"DEBUG: Creating boto3 session with default credentials")
            boto3_session = boto3.session.Session()
        
        bedrock_client = boto3_session.client('bedrock-agent', region_name=region)
        
        # List ALL knowledge bases with pagination
        kb_list = []
        name_filter = f"{stack_prefix}-"
        print(f"DEBUG: Searching for KBs with filter: '{name_filter}'")
        
        # Handle pagination to get all knowledge bases
        next_token = None
        total_kbs = 0
        while True:
            if next_token:
                response = bedrock_client.list_knowledge_bases(maxResults=50, nextToken=next_token)
            else:
                response = bedrock_client.list_knowledge_bases(maxResults=50)
            
            summaries = response.get('knowledgeBaseSummaries', [])
            total_kbs += len(summaries)
            
            for kb in summaries:
                kb_name = kb['name']
                if name_filter.lower() in kb_name.lower():
                    print(f"DEBUG: MATCH - {kb_name}")
                    kb_list.append(kb)
            
            next_token = response.get('nextToken')
            if not next_token:
                break
        
        print(f"DEBUG: Total KBs scanned: {total_kbs}, Matches found: {len(kb_list)}")
        
        if not kb_list:
            print(f"No knowledge bases found with prefix '{stack_prefix}-'")
            return False
        
        print(f"Found {len(kb_list)} knowledge bases to sync")
        
        jobs_started = 0
        total_jobs = 0
        
        for kb in kb_list:
            kb_id = kb['knowledgeBaseId']
            kb_name = kb['name']
            
            print(f"\\n📚 Processing Knowledge Base: {kb_name}")
            print(f"   ID: {kb_id}")
            
            # Get data sources
            try:
                ds_response = bedrock_client.list_data_sources(knowledgeBaseId=kb_id)
                data_sources = ds_response.get('dataSourceSummaries', [])
                
                if not data_sources:
                    print("   ⚠️  No data sources found - they may still be creating")
                    continue
                
                for ds in data_sources:
                    ds_id = ds['dataSourceId']
                    ds_name = ds['name']
                    total_jobs += 1
                    
                    print(f"   📄 Starting ingestion for data source: {ds_name}")
                    
                    try:
                        job_response = bedrock_client.start_ingestion_job(
                            knowledgeBaseId=kb_id,
                            dataSourceId=ds_id,
                            description=f"Ingestion job started via deployment script"
                        )
                        
                        job_id = job_response['ingestionJob']['ingestionJobId']
                        print(f"   ✅ Started ingestion job: {job_id}")
                        jobs_started += 1
                        
                        # Wait 10 seconds between starting ingestion jobs to avoid rate limits
                        if total_jobs > 1:  # Don't wait after the last job
                            print("   ⏳ Waiting 10 seconds before next ingestion job...")
                            time.sleep(10)
                        
                    except ClientError as e:
                        print(f"   ❌ Failed to start ingestion job: {e}")
                        
            except ClientError as e:
                print(f"   ❌ Failed to get data sources: {e}")
        
        print(f"\\n📊 Ingestion Summary:")
        print(f"   Total data sources: {total_jobs}")
        print(f"   Ingestion jobs started: {jobs_started}")
        
        if jobs_started > 0:
            print(f"\\n⏳ Ingestion jobs are running in the background.")
            print(f"   You can monitor progress in the Bedrock console:")
            print(f"   https://{region}.console.aws.amazon.com/bedrock/home?region={region}#/knowledge-bases")
            print(f"\\n💡 Note: Ingestion typically takes 5-15 minutes depending on data size.")
            return True
        else:
            print("\\n⚠️  No ingestion jobs were started")
            return False
            
    except Exception as e:
        print(f"Error syncing data sources: {e}")
        return False

# Call the function
success = sync_knowledge_base_data_sources('${STACK_PREFIX}', '${AWS_REGION}', '${AWS_PROFILE}' if '${AWS_PROFILE}' else None)
exit(0 if success else 1)

EOF
    
    if [ $? -eq 0 ]; then
        print_success "✅ Data source ingestion jobs started successfully"
        print_status "💡 Ingestion jobs are running in the background and will take 5-15 minutes to complete"
        print_status "💡 You can monitor progress in the AWS Bedrock console"
    else
        print_warning "⚠️  Some data source ingestion jobs may have failed"
    fi
}

create_agentcore_memory() {
    print_status "Creating shared AgentCore memory for all deployed agents..."
    
    # CHECK IDEMPOTENCY: If memory ID already exists in SSM, skip creation
    local ssm_param_name="/${STACK_PREFIX}/${UNIQUE_ID}/agentcore_memory_id"
    local existing_memory_id=""
    
    if [ -n "$AWS_PROFILE" ]; then
        existing_memory_id=$(aws ssm get-parameter --name "$ssm_param_name" --region "$AWS_REGION" --profile "$AWS_PROFILE" --query 'Parameter.Value' --output text 2>/dev/null || echo "")
    else
        existing_memory_id=$(aws ssm get-parameter --name "$ssm_param_name" --region "$AWS_REGION" --query 'Parameter.Value' --output text 2>/dev/null || echo "")
    fi
    
    if [ -n "$existing_memory_id" ] && [ "$existing_memory_id" != "None" ]; then
        print_status "✅ Shared AgentCore memory already exists (from SSM): $existing_memory_id"
        print_status "   Skipping memory creation (idempotent)"
        return 0
    fi
    
    # Also check the local memory record file
    local memory_record_file="${PROJECT_ROOT}/.memory-record-${STACK_PREFIX}-${UNIQUE_ID}.json"
    if [ -f "$memory_record_file" ]; then
        local file_memory_id=$($PYTHON_CMD -c "
import json
try:
    with open('$memory_record_file', 'r') as f:
        data = json.load(f)
    print(data.get('memory_record_id', ''))
except:
    print('')
" 2>/dev/null)
        
        if [ -n "$file_memory_id" ] && [ "$file_memory_id" != "" ]; then
            print_status "✅ Shared AgentCore memory already exists (from local file): $file_memory_id"
            print_status "   Storing in SSM for runtime retrieval..."
            store_agentcore_memory_id_in_ssm "$file_memory_id" || return 1
            return 0
        fi
    fi
    
    # No existing memory found — proceed with creation
    
    # Setup Python environment with required dependencies
    setup_python_environment
    
    # Install bedrock-agentcore package if not already installed
    if ! $PYTHON_CMD -c "import bedrock_agentcore" 2>/dev/null; then
        print_status "Installing bedrock-agentcore package..."
        $PYTHON_CMD -m pip install bedrock-agentcore --quiet
        if [ $? -ne 0 ]; then
            print_error "❌ Failed to install bedrock-agentcore package"
            return 1
        fi
        print_success "✅ bedrock-agentcore package installed"
    fi
    
    # Create ONE memory record using the simple script
    local memory_script="${PROJECT_ROOT}/agentcore/deployment/create_simple_memory.py"
    if [ ! -f "$memory_script" ]; then
        print_error "❌ Memory creation script not found: $memory_script"
        return 1
    fi
    
    print_status "Creating ONE shared memory record..."
    
    # Set AWS profile if provided
    if [ -n "$AWS_PROFILE" ]; then
        export AWS_PROFILE="$AWS_PROFILE"
    fi
    
    # Define output file for memory record ID
    local memory_record_file="${PROJECT_ROOT}/.memory-record-${STACK_PREFIX}-${UNIQUE_ID}.json"
    
    if $PYTHON_CMD "$memory_script" \
        --stack-prefix "$STACK_PREFIX" \
        --unique-id "$UNIQUE_ID" \
        --aws-region "$AWS_REGION" \
        --output-file "$memory_record_file"; then
        print_success "✅ Shared AgentCore memory created successfully"
        
        # Verify the memory record file was created
        if [ -f "$memory_record_file" ]; then
            local memory_record_id=$($PYTHON_CMD -c "
import json
try:
    with open('$memory_record_file', 'r') as f:
        data = json.load(f)
    print(data.get('memory_record_id', ''))
except:
    print('')
" 2>/dev/null)
            
            if [ -n "$memory_record_id" ]; then
                print_status "💾 Memory record ID saved: $memory_record_id"
                print_status "📄 Memory record file: $memory_record_file"
                
                # Store memory ID in SSM Parameter Store for runtime retrieval
                store_agentcore_memory_id_in_ssm "$memory_record_id" || return 1
            else
                print_error "❌ Could not read memory record ID from $memory_record_file"
                return 1
            fi
        else
            print_error "❌ Memory record file was not created: $memory_record_file"
            return 1
        fi
    else
        # The runtime reads the memory ID from SSM and the UI looks the memory up by
        # name, so deploying agents without one leaves every turn without memory.
        print_error "❌ Failed to create shared AgentCore memory in ${AWS_REGION} (see the error above)"
        return 1
    fi
}

# Print the real AgentCore memory ID (<name>-<suffix>) for this stack from SSM,
# falling back to the local memory record file. Prints nothing if neither has it.
resolve_agentcore_memory_id() {
    local ssm_param_name="/${STACK_PREFIX}/${UNIQUE_ID}/agentcore_memory_id"
    local resolved=""
    resolved=$(aws_cmd ssm get-parameter --name "$ssm_param_name" --region "$AWS_REGION" \
        --query 'Parameter.Value' --output text 2>/dev/null || true)
    if [ -z "$resolved" ] || [ "$resolved" = "None" ]; then
        local memory_record_file="${PROJECT_ROOT}/.memory-record-${STACK_PREFIX}-${UNIQUE_ID}.json"
        if [ -f "$memory_record_file" ]; then
            resolved=$($PYTHON_CMD -c "import json,sys; print(json.load(open(sys.argv[1])).get('memory_record_id',''))" \
                "$memory_record_file" 2>/dev/null || true)
        fi
    fi
    [ "$resolved" = "None" ] && resolved=""
    printf '%s' "$resolved"
}

# Function to store AgentCore memory ID in SSM Parameter Store
# This allows the handler to retrieve the memory ID at runtime without environment variables
store_agentcore_memory_id_in_ssm() {
    local memory_id="$1"
    
    if [ -z "$memory_id" ]; then
        print_warning "⚠️  No memory ID provided, skipping SSM storage"
        return 1
    fi
    
    local ssm_param_name="/${STACK_PREFIX}/${UNIQUE_ID}/agentcore_memory_id"
    
    print_status "Storing AgentCore memory ID in SSM Parameter Store..."
    print_status "  Parameter: $ssm_param_name"
    print_status "  Memory ID: $memory_id"
    
    # Build AWS CLI command with optional profile
    local ssm_cmd="aws ssm put-parameter"
    ssm_cmd="$ssm_cmd --name \"$ssm_param_name\""
    ssm_cmd="$ssm_cmd --value \"$memory_id\""
    ssm_cmd="$ssm_cmd --type String"
    ssm_cmd="$ssm_cmd --overwrite"
    ssm_cmd="$ssm_cmd --region $AWS_REGION"
    ssm_cmd="$ssm_cmd --description \"AgentCore shared memory ID for ${STACK_PREFIX}-${UNIQUE_ID}\""
    
    if [ -n "$AWS_PROFILE" ]; then
        ssm_cmd="$ssm_cmd --profile $AWS_PROFILE"
    fi
    
    # Execute the command
    if eval "$ssm_cmd" > /dev/null 2>&1; then
        print_success "✅ AgentCore memory ID stored in SSM Parameter Store"
        print_status "   Parameter: $ssm_param_name"
        print_status "   Memory ID: $memory_id"
        print_status "   Agents can retrieve this at runtime using:"
        print_status "   aws ssm get-parameter --name \"$ssm_param_name\" --region $AWS_REGION"
        return 0
    else
        print_warning "⚠️  Failed to store AgentCore memory ID in SSM Parameter Store"
        print_warning "   Agents will fall back to MEMORY_ID environment variable"
        return 1
    fi
}

deploy_agent_via_toolkit() {
    # Deploy an AgentCore agent using the AgentCore Starter Toolkit CLI (no Docker required)
    # Uses CodeBuild-based deployment: agentcore configure + agentcore launch
    local agent_name="$1"
    local agentcore_agent_name="$2"
    local agent_dir="$3"
    
    print_status "🔧 Deploying via AgentCore Starter Toolkit (no Docker required)"
    print_status "   Agent: $agent_name → $agentcore_agent_name"
    
    # Ensure the pinned AgentCore Starter Toolkit CLI is present in the venv.
    # setup_python_environment() installs it, but that function is skipped on
    # some runs (e.g. when an existing unique-id file is reused), so ensure it
    # here. setup_python_environment() is idempotent.
    if [ ! -x "$AGENTCORE_BIN" ]; then
        print_status "AgentCore CLI not present in venv yet — setting up Python environment..."
        setup_python_environment
    fi
    if [ ! -x "$AGENTCORE_BIN" ]; then
        print_error "agentcore CLI still not found in venv at: $AGENTCORE_BIN"
        print_error "The pinned toolkit install may have failed; check pip output above."
        return 1
    fi
    
    print_status "✅ AgentCore CLI available: $("$AGENTCORE_BIN" --version 2>/dev/null || echo 'installed')"
    
    # Determine AgentCore region
    local toolkit_region="$AWS_REGION"
    if [[ "$AWS_REGION" == eu-* ]]; then
        toolkit_region="eu-central-1"
        print_status "EU region detected, using AgentCore region: $toolkit_region"
    fi
    
    # Convert agent name to valid AgentCore runtime name
    # AgentCore --name requires: start with letter, letters/numbers/underscores only, 1-48 chars
    # The toolkit internally derives ECR-compatible names from this
    local runtime_name=$(echo "${agentcore_agent_name}" | tr '[:upper:]' '[:lower:]' | sed 's/-/_/g')
    
    # MEMORY_ID must be the real memory ID (<name>-<suffix>). The bare name
    # ${STACK_PREFIX}memory${UNIQUE_ID} is rejected by the handler, which only
    # accepts ids containing "-".
    local memory_id
    memory_id=$(resolve_agentcore_memory_id)
    if [ -z "$memory_id" ]; then
        print_error "❌ No AgentCore memory ID in SSM (/${STACK_PREFIX}/${UNIQUE_ID}/agentcore_memory_id) or the memory record file"
        return 1
    fi
    print_status "  Memory ID: $memory_id"
    
    
    # Gather runtime ARNs from SSM
    print_status "Gathering runtime ARNs from SSM..."
    local runtimes=""
    local ssm_param="/${STACK_PREFIX}/agentcore_values/${UNIQUE_ID}"
    local ssm_value=""
    if [ -n "$AWS_PROFILE" ]; then
        ssm_value=$(aws ssm get-parameter --name "$ssm_param" --with-decryption --region "$AWS_REGION" --profile "$AWS_PROFILE" --query 'Parameter.Value' --output text 2>/dev/null || echo "")
    else
        ssm_value=$(aws ssm get-parameter --name "$ssm_param" --with-decryption --region "$AWS_REGION" --query 'Parameter.Value' --output text 2>/dev/null || echo "")
    fi
    
    if [ -n "$ssm_value" ] && [ "$ssm_value" != "None" ]; then
        runtimes=$(echo "$ssm_value" | $PYTHON_CMD -c "
import json, sys
try:
    data = json.load(sys.stdin)
    arns = [a.get('runtime_arn','') for a in data.get('agents',[]) if a.get('runtime_arn')]
    print(','.join(arns))
except: print('')
" 2>/dev/null)
    fi
    

    
    # Get or create execution role
    print_status "Checking for existing execution role..."
    local role_arn=""
    
    # Try to find existing role from a previously deployed runtime in SSM
    if [ -n "$ssm_value" ] && [ "$ssm_value" != "None" ]; then
        local existing_runtime_arn=$(echo "$ssm_value" | $PYTHON_CMD -c "
import json, sys
try:
    data = json.load(sys.stdin)
    for a in data.get('agents',[]):
        arn = a.get('runtime_arn','')
        if arn:
            print(arn)
            break
except: pass
" 2>/dev/null)
        
        if [ -n "$existing_runtime_arn" ]; then
            local existing_runtime_id=$(echo "$existing_runtime_arn" | awk -F'/' '{print $NF}')
            if [ -n "$existing_runtime_id" ]; then
                if [ -n "$AWS_PROFILE" ]; then
                    role_arn=$(aws bedrock-agentcore-control get-agent-runtime --agent-runtime-id "$existing_runtime_id" --profile "$AWS_PROFILE" --region "$toolkit_region" --query "roleArn" --output text 2>/dev/null || echo "")
                else
                    role_arn=$(aws bedrock-agentcore-control get-agent-runtime --agent-runtime-id "$existing_runtime_id" --region "$toolkit_region" --query "roleArn" --output text 2>/dev/null || echo "")
                fi
                role_arn=$(echo "$role_arn" | tr -d '\n\r\t ')
                # ENFORCE: Only accept roles that follow the AgentCoreRole- naming pattern
                if [[ "$role_arn" == arn:aws:iam::* ]] && [[ "$role_arn" == *"/AgentCoreRole-"* ]]; then
                    print_status "Using existing execution role from runtime: $role_arn"
                else
                    if [ -n "$role_arn" ] && [[ "$role_arn" != *"/AgentCoreRole-"* ]]; then
                        print_warning "Runtime has non-standard role: $role_arn — will overwrite with AgentCoreRole pattern"
                    fi
                    role_arn=""
                fi
            fi
        fi
    fi
    
    # If no role found from existing runtime, look up the role created by manual deployment
    # Manual deployment creates roles named: AgentCoreRole-{stack_prefix}-{agent_name}-{unique_id}
    if [ -z "$role_arn" ]; then
        print_status "No role from existing runtime, looking for manually-created execution role..."
        local manual_role_name="AgentCoreRole-${agentcore_agent_name}"
        local manual_role_arn=""
        if [ -n "$AWS_PROFILE" ]; then
            manual_role_arn=$(aws iam get-role --role-name "$manual_role_name" --profile "$AWS_PROFILE" --query "Role.Arn" --output text 2>/dev/null || echo "")
        else
            manual_role_arn=$(aws iam get-role --role-name "$manual_role_name" --query "Role.Arn" --output text 2>/dev/null || echo "")
        fi
        manual_role_arn=$(echo "$manual_role_arn" | tr -d '\n\r\t ')
        if [ -n "$manual_role_arn" ] && [[ "$manual_role_arn" == arn:aws:iam::* ]]; then
            role_arn="$manual_role_arn"
            print_status "Found existing execution role: $role_arn"
        else
            # Try any AgentCoreRole for this stack (any agent's role has the same permissions)
            print_status "Looking for any AgentCoreRole for stack ${STACK_PREFIX}-*-${UNIQUE_ID}..."
            local any_role_arn=""
            if [ -n "$AWS_PROFILE" ]; then
                any_role_arn=$(aws iam list-roles --profile "$AWS_PROFILE" --query "Roles[?starts_with(RoleName, 'AgentCoreRole-${STACK_PREFIX}-') && ends_with(RoleName, '-${UNIQUE_ID}')].Arn | [0]" --output text 2>/dev/null || echo "")
            else
                any_role_arn=$(aws iam list-roles --query "Roles[?starts_with(RoleName, 'AgentCoreRole-${STACK_PREFIX}-') && ends_with(RoleName, '-${UNIQUE_ID}')].Arn | [0]" --output text 2>/dev/null || echo "")
            fi
            any_role_arn=$(echo "$any_role_arn" | tr -d '\n\r\t ')
            if [ -n "$any_role_arn" ] && [[ "$any_role_arn" == arn:aws:iam::* ]]; then
                role_arn="$any_role_arn"
                print_status "Found stack execution role: $role_arn"
            else
                # Create the role using deploy_agentcore_manual.py's create_agent_runtime_role
                print_status "No existing execution role found. Creating one with DynamoDB/SSM/Bedrock permissions..."
                local role_creation_output=""
                role_creation_output=$($PYTHON_CMD -c "
import sys, os, logging
logging.basicConfig(level=logging.INFO, stream=sys.stderr)
sys.path.insert(0, '${PROJECT_ROOT}/agentcore/deployment')
os.environ['AWS_REGION'] = '${AWS_REGION}'
from deploy_agentcore_manual import ManualAgentCoreDeployer
deployer = ManualAgentCoreDeployer(
    region='${AWS_REGION}',
    agentcore_region='${toolkit_region}',
    profile='${AWS_PROFILE}' if '${AWS_PROFILE}' else None
)
role_name = 'AgentCoreRole-${agentcore_agent_name}'
arn = deployer.create_agent_runtime_role('${STACK_PREFIX}', role_name)
print(arn)
" 2>&1)
                local role_creation_exit=$?
                # Extract the ARN (last line of output, everything else is logging)
                role_arn=$(echo "$role_creation_output" | grep "^arn:aws:iam" | tail -1 | tr -d '\n\r\t ')
                if [ -z "$role_arn" ] || [ "$role_arn" = "None" ]; then
                    # Show the full output for debugging
                    print_error "Failed to create execution role (exit code: $role_creation_exit):"
                    echo "$role_creation_output" | head -20
                    print_error "The agent REQUIRES an execution role with DynamoDB/SSM/Bedrock permissions."
                    print_error "Either create the role manually or deploy at least one agent via manual mode first."
                    return 1
                else
                    print_status "✅ Created execution role: $role_arn"
                fi
            fi
        fi
    fi
    
    # NOTE: The AgentCore Starter Toolkit's `agentcore configure` always overwrites the Dockerfile.
    # All custom environment variables are passed via `agentcore launch --env` flags instead.
    
    # Run agentcore configure from the agent directory
    print_status "Configuring agent via AgentCore CLI..."
    
    # Execution role is REQUIRED and MUST follow the AgentCoreRole- naming pattern.
    # Always run the ensure step: on an existing role it writes the current policy
    # as a new default version, so permissions added since the role was created
    # (e.g. bedrock:GetInferenceProfile) reach deployments that already exist.
    local expected_role_name="AgentCoreRole-${agentcore_agent_name}"
    if [ -n "$role_arn" ] && [[ "$role_arn" == *"/AgentCoreRole-"* ]]; then
        expected_role_name="${role_arn##*/}"
        print_status "Refreshing permissions on execution role: $expected_role_name"
    else
        if [ -n "$role_arn" ]; then
            print_warning "Rejecting non-standard role: $role_arn"
        fi
        print_status "Creating/ensuring correct execution role: $expected_role_name"
    fi
    role_arn=""

    # Create the role, or refresh its policy if it exists (deploy_agentcore_manual.py)
    local force_role_output=""
    force_role_output=$($PYTHON_CMD -c "
import sys, os, logging
logging.basicConfig(level=logging.INFO, stream=sys.stderr)
sys.path.insert(0, '${PROJECT_ROOT}/agentcore/deployment')
os.environ['AWS_REGION'] = '${AWS_REGION}'
from deploy_agentcore_manual import ManualAgentCoreDeployer
deployer = ManualAgentCoreDeployer(
    region='${AWS_REGION}',
    agentcore_region='${toolkit_region}',
    profile='${AWS_PROFILE}' if '${AWS_PROFILE}' else None
)
role_name = '${expected_role_name}'
arn = deployer.create_agent_runtime_role('${STACK_PREFIX}', role_name)
print(arn)
" 2>&1)
    role_arn=$(echo "$force_role_output" | grep "^arn:aws:iam" | tail -1 | tr -d '\n\r\t ')

    if [ -z "$role_arn" ] || [[ "$role_arn" != *"/AgentCoreRole-"* ]]; then
        print_error "Failed to create or update execution role. Output:"
        echo "$force_role_output" | tail -20
        print_error "Cannot deploy without a valid AgentCoreRole- execution role."
        return 1
    fi
    print_status "✅ Using execution role: $role_arn"
    
    local configure_cmd="$AGENTCORE_BIN configure"
    configure_cmd="$configure_cmd --entrypoint handler.py"
    configure_cmd="$configure_cmd --name $runtime_name"
    configure_cmd="$configure_cmd --non-interactive"
    configure_cmd="$configure_cmd --region $toolkit_region"
    configure_cmd="$configure_cmd --execution-role $role_arn"
    configure_cmd="$configure_cmd --deployment-type container"

    if [ -f "${agent_dir}/requirements.txt" ]; then
        configure_cmd="$configure_cmd --requirements-file ${agent_dir}/requirements.txt"
    fi
    
    print_status "Running: $configure_cmd"
    (cd "$agent_dir" && export_agentcore_aws_env "$toolkit_region" && eval $configure_cmd)
    
    if [ $? -ne 0 ]; then
        print_error "AgentCore configure failed"
        return 1
    fi
    
    print_status "✅ Agent configured successfully"
    
    # Run agentcore deploy (older toolkit: launch) with environment variables
    print_status "Deploying agent via AgentCore CLI (CodeBuild)..."
    local deploy_cmd="$AGENTCORE_BIN $AGENTCORE_DEPLOY_SUBCMD"
    deploy_cmd="$deploy_cmd --agent $runtime_name"
    deploy_cmd="$deploy_cmd --auto-update-on-conflict"
    
    # Pass environment variables
    deploy_cmd="$deploy_cmd --env STACK_PREFIX=$STACK_PREFIX"
    deploy_cmd="$deploy_cmd --env UNIQUE_ID=$UNIQUE_ID"
    deploy_cmd="$deploy_cmd --env AWS_REGION=$AWS_REGION"
    deploy_cmd="$deploy_cmd --env AWS_DEFAULT_REGION=$AWS_REGION"
    deploy_cmd="$deploy_cmd --env AGENT_CONFIG_TABLE=${STACK_PREFIX}-AgentConfig-${UNIQUE_ID}"
    # Progress-milestone table (infrastructure-services stack): external A2A peers
    # append real per-step progress keyed by the A2A context id, and this agent's
    # relay polls it while it waits so the UI shows what the peer is actually
    # doing. Name is deterministic from the stack naming convention; if the table
    # does not exist the relay logs one warning and falls back to elapsed-time
    # updates.
    deploy_cmd="$deploy_cmd --env AAMP_PROGRESS_TABLE=${STACK_PREFIX}-AgentProgress-${UNIQUE_ID}"
    deploy_cmd="$deploy_cmd --env MEMORY_ID=$memory_id"
    deploy_cmd="$deploy_cmd --env ACTOR_ID=AdFabricAgent"
    deploy_cmd="$deploy_cmd --env DOCKER_CONTAINER=1"
    deploy_cmd="$deploy_cmd --env PYTHONDONTWRITEBYTECODE=1"
    deploy_cmd="$deploy_cmd --env PYTHONPATH=/app/agentcore/shared"

    # KB RetrieveAndGenerate model. By default the runtime uses each agent's own
    # configured model_id. Set KB_MODEL_ID (a model ID, inference-profile ID or
    # ARN) only to force one model for every knowledge base query.
    if [ -n "${KB_MODEL_ID:-}" ]; then
        deploy_cmd="$deploy_cmd --env KB_MODEL_ID=$KB_MODEL_ID"
        print_status "KB generation model (override): $KB_MODEL_ID"
    else
        print_status "KB generation model: each agent's configured model"
    fi

    
    if [ -n "$runtimes" ]; then
        deploy_cmd="$deploy_cmd --env RUNTIMES=$runtimes"
    fi
    

    # Visualizations table and AppSync config (from CloudFormation infrastructure-services stack)
    local infra_services_stack="${STACK_PREFIX}-infrastructure-services"
    local viz_table_name=""
    local appsync_endpoint=""
    local appsync_realtime_domain=""
    local appsync_channel_namespace=""
    if [ -n "$AWS_PROFILE" ]; then
        viz_table_name=$(aws cloudformation describe-stacks --stack-name "$infra_services_stack" --region "$AWS_REGION" --profile "$AWS_PROFILE" --query "Stacks[0].Outputs[?OutputKey=='VisualizationsTableName'].OutputValue" --output text 2>/dev/null || echo "")
        appsync_endpoint=$(aws cloudformation describe-stacks --stack-name "$infra_services_stack" --region "$AWS_REGION" --profile "$AWS_PROFILE" --query "Stacks[0].Outputs[?OutputKey=='AppSyncEndpoint'].OutputValue" --output text 2>/dev/null || echo "")
        appsync_realtime_domain=$(aws cloudformation describe-stacks --stack-name "$infra_services_stack" --region "$AWS_REGION" --profile "$AWS_PROFILE" --query "Stacks[0].Outputs[?OutputKey=='AppSyncRealtimeDomain'].OutputValue" --output text 2>/dev/null || echo "")
        appsync_channel_namespace=$(aws cloudformation describe-stacks --stack-name "$infra_services_stack" --region "$AWS_REGION" --profile "$AWS_PROFILE" --query "Stacks[0].Outputs[?OutputKey=='AppSyncChannelNamespace'].OutputValue" --output text 2>/dev/null || echo "")
    else
        viz_table_name=$(aws cloudformation describe-stacks --stack-name "$infra_services_stack" --region "$AWS_REGION" --query "Stacks[0].Outputs[?OutputKey=='VisualizationsTableName'].OutputValue" --output text 2>/dev/null || echo "")
        appsync_endpoint=$(aws cloudformation describe-stacks --stack-name "$infra_services_stack" --region "$AWS_REGION" --query "Stacks[0].Outputs[?OutputKey=='AppSyncEndpoint'].OutputValue" --output text 2>/dev/null || echo "")
        appsync_realtime_domain=$(aws cloudformation describe-stacks --stack-name "$infra_services_stack" --region "$AWS_REGION" --query "Stacks[0].Outputs[?OutputKey=='AppSyncRealtimeDomain'].OutputValue" --output text 2>/dev/null || echo "")
        appsync_channel_namespace=$(aws cloudformation describe-stacks --stack-name "$infra_services_stack" --region "$AWS_REGION" --query "Stacks[0].Outputs[?OutputKey=='AppSyncChannelNamespace'].OutputValue" --output text 2>/dev/null || echo "")
    fi
    viz_table_name=$(echo "$viz_table_name" | tr -d '\n\r\t ')
    appsync_endpoint=$(echo "$appsync_endpoint" | tr -d '\n\r\t ')
    appsync_realtime_domain=$(echo "$appsync_realtime_domain" | tr -d '\n\r\t ')
    appsync_channel_namespace=$(echo "$appsync_channel_namespace" | tr -d '\n\r\t ')
    
    if [ -n "$viz_table_name" ] && [ "$viz_table_name" != "None" ]; then
        deploy_cmd="$deploy_cmd --env VISUALIZATIONS_TABLE_NAME=$viz_table_name"
        print_status "Found visualizations table: $viz_table_name"
    fi
    if [ -n "$appsync_endpoint" ] && [ "$appsync_endpoint" != "None" ]; then
        deploy_cmd="$deploy_cmd --env APPSYNC_ENDPOINT=$appsync_endpoint"
        print_status "Found AppSync endpoint: $appsync_endpoint"
    fi
    if [ -n "$appsync_realtime_domain" ] && [ "$appsync_realtime_domain" != "None" ]; then
        deploy_cmd="$deploy_cmd --env APPSYNC_REALTIME_DOMAIN=$appsync_realtime_domain"
    fi
    if [ -n "$appsync_channel_namespace" ] && [ "$appsync_channel_namespace" != "None" ]; then
        deploy_cmd="$deploy_cmd --env APPSYNC_CHANNEL_NAMESPACE=$appsync_channel_namespace"
    fi
    
    print_status "Running: $AGENTCORE_BIN $AGENTCORE_DEPLOY_SUBCMD --agent $runtime_name --auto-update-on-conflict [+env vars]"
    (cd "$agent_dir" && export_agentcore_aws_env "$toolkit_region" && eval $deploy_cmd)
    
    if [ $? -ne 0 ]; then
        print_error "AgentCore launch failed"
        return 1
    fi
    
    print_status "✅ Agent deployed via toolkit successfully"
    
    # Retrieve the runtime ARN from agentcore status and update tracking file
    print_status "Retrieving runtime information..."
    local status_output=""
    status_output=$(cd "$agent_dir" && "$AGENTCORE_BIN" status --agent "$runtime_name" --verbose 2>/dev/null || echo "")
    
    # Get runtime ARN from AWS API (with retry — the runtime may take a few seconds to appear)
    local deployed_runtime_id=""
    local max_retries=5
    local retry_delay=5
    local attempt=0
    
    while [ $attempt -lt $max_retries ]; do
        attempt=$((attempt + 1))
        
        if [ -n "$AWS_PROFILE" ]; then
            deployed_runtime_id=$(aws bedrock-agentcore-control list-agent-runtimes --profile "$AWS_PROFILE" --region "$toolkit_region" --output json 2>/dev/null | $PYTHON_CMD -c "
import json, sys
try:
    data = json.load(sys.stdin)
    for r in data.get('agentRuntimes',[]):
        if r.get('agentRuntimeName') == '${runtime_name}':
            print(r.get('agentRuntimeId',''))
            break
except: pass
" 2>/dev/null)
        else
            deployed_runtime_id=$(aws bedrock-agentcore-control list-agent-runtimes --region "$toolkit_region" --output json 2>/dev/null | $PYTHON_CMD -c "
import json, sys
try:
    data = json.load(sys.stdin)
    for r in data.get('agentRuntimes',[]):
        if r.get('agentRuntimeName') == '${runtime_name}':
            print(r.get('agentRuntimeId',''))
            break
except: pass
" 2>/dev/null)
        fi
        
        deployed_runtime_id=$(echo "$deployed_runtime_id" | tr -d '\n\r\t ')
        
        if [ -n "$deployed_runtime_id" ] && [ "$deployed_runtime_id" != "None" ]; then
            break
        fi
        
        if [ $attempt -lt $max_retries ]; then
            print_status "Runtime not yet visible in API (attempt $attempt/$max_retries), waiting ${retry_delay}s..."
            sleep $retry_delay
        fi
    done
    
    if [ -n "$deployed_runtime_id" ] && [ "$deployed_runtime_id" != "None" ]; then
        print_status "✅ Runtime ID: $deployed_runtime_id"
        
        # Get account ID for ARN construction
        local account_id=""
        if [ -n "$AWS_PROFILE" ]; then
            account_id=$(aws sts get-caller-identity --profile "$AWS_PROFILE" --query 'Account' --output text 2>/dev/null || echo "")
        else
            account_id=$(aws sts get-caller-identity --query 'Account' --output text 2>/dev/null || echo "")
        fi
        
        local runtime_arn="arn:aws:bedrock-agentcore:${toolkit_region}:${account_id}:runtime/${deployed_runtime_id}"
        
        # Update tracking file
        local tracking_file="${PROJECT_ROOT}/.agentcore-agents-${STACK_PREFIX}-${UNIQUE_ID}.json"
        $PYTHON_CMD << TOOLKIT_TRACKING_EOF
import json, os
from datetime import datetime

tracking_file = "${tracking_file}"
agent_name = "${agentcore_agent_name}"
runtime_id = "${deployed_runtime_id}"
runtime_arn = "${runtime_arn}"
stack_prefix = "${STACK_PREFIX}"
unique_id = "${UNIQUE_ID}"

if os.path.exists(tracking_file):
    with open(tracking_file, 'r') as f:
        config = json.load(f)
else:
    config = {
        "deployed_agents": [],
        "deployment_time": datetime.utcnow().strftime("%Y-%m-%dT%H:%M:%SZ"),
        "stack_prefix": stack_prefix,
        "unique_id": unique_id,
    }

if "deployed_agents" not in config:
    config["deployed_agents"] = []

agent_info = {
    "name": agent_name,
    "runtime_id": runtime_id,
    "runtime_arn": runtime_arn,
    "container_uri": "toolkit-codebuild-deploy",
    "deployment_time": datetime.utcnow().strftime("%Y-%m-%dT%H:%M:%SZ"),
    "memory_config": {"memory_id": f"{stack_prefix}memory{unique_id}"},
    "external_tools": [],
    "runtime_name": agent_name.lower().replace("-", "_"),
    "deploy_method": "toolkit"
}

existing_idx = None
for i, a in enumerate(config["deployed_agents"]):
    if isinstance(a, dict) and a.get("name") == agent_name:
        existing_idx = i
        break

if existing_idx is not None:
    config["deployed_agents"][existing_idx] = agent_info
else:
    config["deployed_agents"].append(agent_info)

with open(tracking_file, 'w') as f:
    json.dump(config, f, indent=2)

print(f"Tracking file updated: {tracking_file}")
TOOLKIT_TRACKING_EOF
        
        print_status "✅ Tracking file updated with runtime information"
    else
        print_warning "Could not retrieve runtime ID - tracking file may be incomplete"
        print_warning "You can check status with: agentcore status --agent $runtime_name"
    fi
    
    return 0
}

detect_and_deploy_agentcore_agents() {
    print_step "Step 10: Deploying AgentCore agents (after config upload)..."
    
    
    local agentcore_dir="${PROJECT_ROOT}/agentcore/deployment/agent"
    
    if [ ! -d "$agentcore_dir" ]; then
        print_status "No AgentCore agents directory found, skipping AgentCore deployment"
        return 0
    fi
    
    # Determine deployment method: Docker or Toolkit
    # Default is toolkit (no Docker required). Set DEPLOY_METHOD=docker to force Docker deployment.
    local use_toolkit=true
    
    if [ "${DEPLOY_METHOD:-}" = "docker" ]; then
        print_status "🐳 DEPLOY_METHOD=docker — using Docker-based deployment (build_and_deploy.sh)"
        use_toolkit=false
        
        # Verify Docker is available when explicitly requested
        if ! command -v docker &> /dev/null; then
            print_error "DEPLOY_METHOD=docker but Docker is not installed"
            print_error "Install Docker or remove DEPLOY_METHOD to use the default toolkit deployment"
            return 1
        fi
        if ! docker info &> /dev/null 2>&1; then
            print_error "DEPLOY_METHOD=docker but Docker daemon is not running or inaccessible"
            print_error "Start Docker or remove DEPLOY_METHOD to use the default toolkit deployment"
            return 1
        fi
    else
        print_status "🔧 Using AgentCore Starter Toolkit deployment (default, no Docker required)"
        print_status "   Set DEPLOY_METHOD=docker to use Docker-based deployment instead"
    fi
    
    # Find AgentCore agents
    local agentcore_agents=("AdFabricAgent")
    # for agent_dir in "$agentcore_dir"/*; do
    #     if [ -d "$agent_dir" ] && [ -f "$agent_dir/config.json" ]; then
    #         local agent_name=$(basename "$agent_dir")
    #         agentcore_agents+=("$agent_name")
    #     fi
    # done
    
    if [ ${#agentcore_agents[@]} -eq 0 ]; then
        print_status "No AgentCore agents found, skipping AgentCore deployment"
        return 0
    fi
    
    print_status "Found ${#agentcore_agents[@]} AgentCore agents: ${agentcore_agents[*]}"
    
    # Create shared memory BEFORE deploying agents so it exists when agents start
    if ! create_agentcore_memory; then
        print_error "❌ Stopping before the agent deploy: no AgentCore memory for ${STACK_PREFIX}/${UNIQUE_ID}."
        print_error "   Fix the error above, then re-run: $0 --resume-at 10 --stack-prefix $STACK_PREFIX --unique-id $UNIQUE_ID --region $AWS_REGION"
        return 1
    fi
    
    # Deploy each AgentCore agent
    local deployed_agents=()
    local a2a_agents_deployed=()
    local standard_agents_deployed=()
    
    for agent_name in "${agentcore_agents[@]}"; do
        # Create AgentCore agent name with stack prefix and unique ID suffix
        local agentcore_agent_name="${STACK_PREFIX}-${agent_name}-${UNIQUE_ID}"
        local agent_dir="${agentcore_dir}"
        
        print_status "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        print_status "Deploying AgentCore agent: $agent_name as $agentcore_agent_name"
        print_status "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        
        # Check if this is an A2A-enabled agent
        # local agent_config_file="${agent_dir}/config.json"
        local is_a2a=false
        # local a2a_deployment_success=false
        
        # if is_a2a_agent "$agent_config_file"; then
        #     is_a2a=true
        #     print_status "🔗 A2A-enabled agent detected: $agent_name"
            
        #     # Use A2A deployment orchestration function
        #     if deploy_a2a_agent "$agent_name" "$agent_dir" "$agentcore_agent_name"; then
        #         a2a_deployment_success=true
        #         print_success "✅ A2A orchestration completed for: $agent_name"
        #     else
        #         print_error "❌ A2A orchestration failed for: $agent_name"
        #         print_error "   Skipping deployment of this agent"
        #         print_error "   Check logs above for specific A2A deployment errors"
        #         continue
        #     fi
        # else
        #     print_status "📦 Standard AgentCore agent: $agent_name"
        # fi
        
        # Deploy using Docker (build_and_deploy.sh) or Toolkit (agentcore CLI)
        if [ "$use_toolkit" = true ]; then
            # Toolkit deployment path (no Docker required)
            print_status "🔧 Deploying via AgentCore Starter Toolkit: $agent_name"
            if deploy_agent_via_toolkit "$agent_name" "$agentcore_agent_name" "$agent_dir"; then
                deployed_agents+=("$agentcore_agent_name")
                standard_agents_deployed+=("$agent_name")
                print_success "✅ Agent '$agent_name' deployed via toolkit as '$agentcore_agent_name'"
            else
                print_warning "⚠️ Failed to deploy AgentCore agent via toolkit: $agent_name"
                print_warning "   Check agentcore CLI logs above for details"
            fi
        else
            # Docker deployment path (original build_and_deploy.sh)
            local deploy_script="${PROJECT_ROOT}/agentcore/deployment/build_and_deploy.sh"
            if [ -f "$deploy_script" ]; then
                export AWS_REGION="$AWS_REGION"
                # Never export an empty AWS_PROFILE — the child would look for a
                # profile named "" instead of using the default credential chain.
                if [ -n "${AWS_PROFILE:-}" ]; then
                    export AWS_PROFILE="$AWS_PROFILE"
                else
                    unset AWS_PROFILE
                fi
                export STACK_PREFIX="$STACK_PREFIX"
                export UNIQUE_ID="$UNIQUE_ID"
                export AGENTCORE_AGENT_NAME="$agentcore_agent_name"
                
                # A2A environment variables are already exported by deploy_a2a_agent if needed
                
                print_status "Deploying runtime for: $agent_name"
                if "$deploy_script" "$agent_name"; then
                    deployed_agents+=("$agentcore_agent_name")
                    standard_agents_deployed+=("$agent_name")
                    print_success "✅ Standard agent '$agent_name' deployed successfully as '$agentcore_agent_name'"
                else
                    print_warning "⚠️ Failed to deploy AgentCore agent: $agent_name"
                    print_warning "   Runtime deployment failed - check build_and_deploy.sh logs"
                fi
                
                # Unset A2A environment variables after each deployment
                unset A2A_POOL_ID A2A_CLIENT_ID A2A_DISCOVERY_URL A2A_PROTOCOL
            else
                print_warning "⚠️ AgentCore deployment script not found: $deploy_script"
            fi
        fi
    done
    
    # Report deployment summary
    print_status "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    print_status "AgentCore Deployment Summary"
    print_status "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    print_status "Total agents deployed: ${#deployed_agents[@]}"
    if [ ${#a2a_agents_deployed[@]} -gt 0 ]; then
        print_status "🔗 A2A agents deployed (${#a2a_agents_deployed[@]}): ${a2a_agents_deployed[*]}"
    fi
    if [ ${#standard_agents_deployed[@]} -gt 0 ]; then
        print_status "📦 Standard agents deployed (${#standard_agents_deployed[@]}): ${standard_agents_deployed[*]}"
    fi
    print_status "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    
    if [ ${#deployed_agents[@]} -gt 0 ]; then
        print_success "✅ AgentCore agents deployed: ${deployed_agents[*]}"
        
        # DO NOT CREATE THE FILE HERE - let build_and_deploy.sh handle it completely
        # The build_and_deploy.sh script will create the file with proper runtime information
        local agentcore_info_file="${PROJECT_ROOT}/.agentcore-agents-${STACK_PREFIX}-${UNIQUE_ID}.json"
        
        print_status "💾 AgentCore runtime information should be saved by build_and_deploy.sh to: $agentcore_info_file"
        
        # Check if the file was created with runtime information
        if [ -f "$agentcore_info_file" ]; then
            local has_runtime_info=$($PYTHON_CMD -c "
import json
import sys
try:
    with open('$agentcore_info_file', 'r') as f:
        data = json.load(f)
    deployed_agents = data.get('deployed_agents', [])
    # Check if any agent has runtime information (new format)
    for agent in deployed_agents:
        if isinstance(agent, dict) and agent.get('runtime_id'):
            print('true')
            sys.exit(0)
    print('false')
except:
    print('false')
" 2>/dev/null || echo 'false')
            
            if [ "$has_runtime_info" = "true" ]; then
                print_status "✅ AgentCore agents file contains proper runtime information"
            else
                print_warning "⚠️  AgentCore agents file exists but lacks runtime information"
                print_warning "This indicates the build_and_deploy.sh script may have failed to save runtime details"
            fi
        else
            print_warning "⚠️  No AgentCore agents file found"
            print_warning "This indicates the build_and_deploy.sh script may have failed completely"
        fi
        
        # AgentCore agents are now integrated into the main aws-config.json file
        # No separate agentcore-agents.json file is needed
        print_status "📄 AgentCore agents will be integrated into aws-config.json during config generation"
        
        
    else
        print_warning "⚠️ No AgentCore agents were successfully deployed"
        
        # Create empty file to indicate no agents were deployed
        local agentcore_info_file="${PROJECT_ROOT}/.agentcore-agents-${STACK_PREFIX}-${UNIQUE_ID}.json"
        cat > "$agentcore_info_file" << EOF
{
  "deployed_agents": [],
  "deployment_time": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "stack_prefix": "$STACK_PREFIX",
  "unique_id": "$UNIQUE_ID",
  "note": "No AgentCore agents were deployed"
}
EOF
        print_status "💾 Created empty AgentCore agents file: $agentcore_info_file"
    fi
    # Store AgentCore values in SSM Parameter Store
    if [ ${#deployed_agents[@]} -gt 0 ]; then
        print_status "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        print_status "Storing AgentCore runtime configuration in SSM Parameter Store"
        print_status "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        
        local ssm_store_script="${PROJECT_ROOT}/agentcore/deployment/store_agentcore_values.sh"
        if [ -f "$ssm_store_script" ]; then
            local ssm_cmd="$ssm_store_script --stack-prefix $STACK_PREFIX --unique-id $UNIQUE_ID --region $AWS_REGION"
            if [ -n "$AWS_PROFILE" ]; then
                ssm_cmd="$ssm_cmd --profile $AWS_PROFILE"
            fi
            
            if $ssm_cmd; then
                print_success "✅ AgentCore runtime configuration stored in SSM Parameter Store"
                print_status "   Parameter: /${STACK_PREFIX}/agentcore_values/${UNIQUE_ID}"
                print_status "   This configuration includes runtime ARNs and bearer tokens"
                print_status "   UI and other components can retrieve this configuration from SSM"
            else
                print_warning "⚠️  Failed to store AgentCore configuration in SSM Parameter Store"
                print_warning "   Runtime configuration is still available in local tracking file"
                print_warning "   You can manually store it later using: $ssm_store_script"
            fi
        else
            print_warning "⚠️  SSM storage script not found: $ssm_store_script"
            print_warning "   Runtime configuration is only available in local tracking file"
        fi
        
        print_status "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    fi
    
    # Memory was already created before agent deployment (above)
    # Add user prompt after AgentCore deployment completion
    if [ "$INTERACTIVE_MODE" = true ] && [ "$SKIP_CONFIRMATIONS" != true ]; then
        echo ""
        print_success "🎉 Step 10 Complete: AgentCore agents have been deployed!"
        print_status "The following steps remain:"
        print_status "  - Step 11: Generate AWS configuration"
        print_status "  - Step 12: Warm up agent runtimes"
        print_status "  - Step 13: Deploy Quick MCP Gateway (optional — you will be asked)"
        echo ""
        printf "Continue with remaining deployment steps? (Y/n): "
        read -r continue_response
        if [[ "$continue_response" =~ ^[Nn]$ ]]; then
            print_status "Deployment paused after Step 10. You can resume later by running the script again."
            print_status "Current progress has been saved and the script will resume from Step 11 (UI configuration)."
            exit 0
        fi
        print_status "Continuing with remaining deployment steps..."
        echo ""
    fi
}

# Function to generate UI configuration
generate_ui_config() {
    print_step "Step 11: Generating UI configuration..."
    
    # Create assets directory
    ANGULAR_ASSETS_DIR="${PROJECT_ROOT}/bedrock-adtech-demo/src/assets"
    GLOBAL_CONFIG="${PROJECT_ROOT}/agentcore/deployment/agent/global_configuration.json"
    
    mkdir -p "$ANGULAR_ASSETS_DIR"

    # Re-declare every already-wired external agent BEFORE the config is copied
    # into the UI bundle. This step ships the config the UI reads, so it must not
    # publish one in which a wired external agent looks unconnected: the Angular
    # app derives an agent's collaborators from `tool_agent_names` and its chat
    # bubble colour from `configured_colors`, and an `external_agent_configs`
    # entry populates neither.
    #
    # Needs no ARNs, no credentials and no template — it only re-declares what the
    # config already holds. So it is a no-op on a deployment that never installed
    # the optional external agents, and it repairs a config that an earlier
    # release stripped. DynamoDB is patched too, because the running UI and the
    # agent runtimes read the live item rather than this file.
    ensure_external_agent_connections_declared

    cp "$GLOBAL_CONFIG" "$ANGULAR_ASSETS_DIR"
    # Generate aws-config.json 
    CONFIG_FILE="$ANGULAR_ASSETS_DIR/aws-config.json"
    
    local config_script="${SCRIPT_DIR}/generate_aws_config.py"
    
    if [ ! -f "$config_script" ]; then
        print_warning "UI config generator not found, skipping UI configuration"
        return 0
    fi
    
    print_status "Generating aws-config.json for UI..."
    
    # Setup Python environment for UI config generation
    setup_python_environment
    
    # The generator takes the sso block from the core stack's SSO outputs, so the UI
    # follows the stack and needs no SSO arguments here.
    if $PYTHON_CMD "$config_script" generate --prefix "${STACK_PREFIX}" --suffix "${UNIQUE_ID}" --region "${AWS_REGION}" --profile "${AWS_PROFILE}" --output "${CONFIG_FILE}"; then
        print_success "✅ UI configuration generated successfully"
    else
        print_warning "⚠️  Failed to generate UI configuration"
    fi
    
    # Get infrastructure outputs for UI deployment
    local infrastructure_core_stack="${STACK_PREFIX}-infrastructure-core"
    local ui_bucket=$(get_stack_output "$infrastructure_core_stack" "UIBucketName")
    local cloudfront_id=$(get_stack_output "$infrastructure_core_stack" "UICloudFrontDistributionId")
    local ui_url=$(get_stack_output "$infrastructure_core_stack" "UIUrl")
    
    if [ -z "$ui_bucket" ] || [ "$ui_bucket" = "None" ]; then
        print_warning "UI bucket not found, skipping UI deployment"
        return 0
    fi
    
    print_status "UI bucket: $ui_bucket"
    print_status "CloudFront distribution: $cloudfront_id"
    print_status "UI URL: $ui_url"
    
    # Define paths
    local ui_path="${PROJECT_ROOT}/bedrock-adtech-demo"
    local dist_path="${ui_path}/dist"
    
    # Check if Angular project directory exists
    if [ ! -d "$ui_path" ]; then
        print_error "Angular project directory not found: $ui_path"
        return 1
    fi
    
    # Check if Node.js and npm are available
    if ! command -v node &> /dev/null; then
        print_error "Node.js is required but not installed. Please install Node.js first."
        return 1
    fi
    
    if ! command -v npm &> /dev/null; then
        print_error "npm is required but not installed. Please install npm first."
        return 1
    fi
    
    # Navigate to Angular project directory
    print_status "Building Angular application..."
    cd "$ui_path" 
    
    # Check if package.json exists and has a build script
    if [ ! -f "package.json" ]; then
        print_error "package.json not found in Angular project directory"
        cd - > /dev/null
        return 1
    fi
    
    # Check if the build script exists in package.json
    if ! grep -q '"build"' "package.json"; then
        print_error "No 'build' script found in package.json"
        print_error "Please ensure the Angular project is properly configured"
        cd - > /dev/null
        return 1
    fi
    
    print_status "Installing npm dependencies..."
    if ! npm install; then
        print_error "Failed to install npm dependencies"
        cd - > /dev/null
        return 1
    fi
    
    # Clean previous build
    print_status "Cleaning previous build..."
    if [ -d "$dist_path" ]; then
        rm -rf "$dist_path"
    fi
    
    # Build for production
    print_status "Building Angular app for production..."
    print_status "Current directory: $(pwd)"
    print_status "Node version: $(node --version)"
    print_status "NPM version: $(npm --version)"
    print_status "Angular CLI version: $(npx ng version --skip-git 2>/dev/null | head -1 || echo 'Angular CLI not found')"
    
    # Run the build command
    if ! npm run build; then
        print_error "Failed to build Angular application"
        print_error "Build logs above should show the specific error"
        cd - > /dev/null
        return 1
    fi
    
    # Check if build output exists
    if [ ! -d "$dist_path" ]; then
        print_error "Build output directory not found: $dist_path"
        cd - > /dev/null
        return 1
    fi
    
    # Find the actual build output directory
    local build_output=""
    if [ -d "${dist_path}/bedrock-adtech-demo" ]; then
        build_output="${dist_path}/bedrock-adtech-demo"
    elif [ -d "${dist_path}/browser" ]; then
        build_output="${dist_path}/browser"
    else
        # Just use the dist directory if specific subdirectories aren't found
        build_output="${dist_path}"
    fi
    
    print_status "Using build output directory: $build_output"
    
    # Check if the build output directory has files
    if [ ! -d "$build_output" ] || [ -z "$(ls -A "$build_output" 2>/dev/null)" ]; then
        print_error "Build output directory is empty or not found: $build_output"
        cd - > /dev/null
        return 1
    fi
    
    print_status "✅ Build completed successfully!"
    print_status "Build output directory: $build_output"
    print_status "Contents of build output:"
    ls -la "$build_output" 2>/dev/null
    
    # Deploy to S3
    print_status "🚀 Deploying to S3 bucket: $ui_bucket"
    
    # Count files to upload
    local file_count=$(find "$build_output" -type f | wc -l)
    print_status "Found $file_count files to upload"
    
    # Empty the bucket first (preserve config-versions)
    print_status "Clearing existing files from S3 bucket (preserving config-versions)..."
    
    # Get list of all objects except config-versions
    local objects_to_delete=$(aws_cmd s3api list-objects-v2 --bucket "$ui_bucket" --region "$AWS_REGION" --query 'Contents[?!starts_with(Key, `config-versions/`)].Key' --output text 2>/dev/null || echo "")
    
    if [ -n "$objects_to_delete" ] && [ "$objects_to_delete" != "None" ]; then
        # Delete objects that are not in config-versions folder
        for obj in $objects_to_delete; do
            if [[ "$obj" != config-versions/* ]]; then
                aws_cmd s3 rm "s3://$ui_bucket/$obj" --region "$AWS_REGION" 2>/dev/null || true
            fi
        done
        print_status "Cleared UI bucket contents (preserved config-versions folder)"
    else
        print_status "UI bucket contains only config-versions or is empty"
    fi
    
    # Sync files to S3
    print_status "📤 Uploading files to S3 bucket: $ui_bucket"
    if aws_cmd s3 sync "$build_output" "s3://$ui_bucket" --delete --region "$AWS_REGION"; then
        print_status "✅ Successfully uploaded files to S3!"
    else
        print_error "❌ Failed to sync files to S3"
        cd - > /dev/null
        return 1
    fi
    
    # Return to original directory
    cd - > /dev/null
    
    # Copy tab configurations to S3 creatives bucket
    copy_tab_configurations_to_s3
    
    # Invalidate CloudFront cache if distribution ID is available
    if [ -n "$cloudfront_id" ] && [ "$cloudfront_id" != "None" ]; then
        print_status "Invalidating CloudFront cache..."
        if aws_cmd cloudfront create-invalidation --distribution-id "$cloudfront_id" --paths "/*" --region "$AWS_REGION" > /dev/null; then
            print_status "CloudFront invalidation created successfully"
        else
            print_warning "Failed to create CloudFront invalidation. Cache may serve old content."
        fi
    fi
    
    print_success "✅ Angular UI deployed successfully!"
    print_status "🌐 UI URL: $ui_url"
    print_status "📝 Note: It may take a few minutes for the CloudFront invalidation to complete"
    
    
    return 0
}

# Settle UNIQUE_ID for a cleanup run: --unique-id wins, then the .unique-id file from the deploy.
# Exits if neither is available, since every cleanup filter keys off it.
resolve_unique_id_for_cleanup() {
    if [ -n "$UNIQUE_ID" ]; then
        print_status "Using user-provided unique ID: $UNIQUE_ID"
        return 0
    fi
    local id_file="${PROJECT_ROOT}/.unique-id-${STACK_PREFIX}-${AWS_REGION}"
    if [ -f "$id_file" ]; then
        UNIQUE_ID=$(cat "$id_file" 2>/dev/null)
        print_status "Using unique ID from file: $UNIQUE_ID"
        return 0
    fi
    print_error "Unique ID not provided and file not found."
    print_error "Please either:"
    print_error "  1. Provide --unique-id parameter"
    print_error "  2. Run cleanup from the same directory where deployment was run"
    print_error "Expected file: $id_file"
    exit 1
}

# Function to cleanup the entire ecosystem
cleanup_ecosystem() {
    print_step "🧹 ECOSYSTEM CLEANUP"
    print_warning "This will delete ALL resources created by this deployment script."
    print_warning "This action is IRREVERSIBLE and will permanently delete:"
    print_warning "  - All AgentCore agents, runtimes, ECR repositories, and IAM roles"
    print_warning "  - AdCP reference agents (Phase 9): their stacks, runtimes, Cognito pool, UI, buckets and tables"
    print_warning "  - AdCP MCP Gateway Lambda functions and resources"
    print_warning "  - All knowledge bases and data sources"
    print_warning "  - All S3 bucket contents"
    print_warning "  - All CloudFormation stacks"
    print_warning "  - All OpenSearch vector indices"
    print_warning "  - All Docker images (local)"
    echo ""
    
    resolve_unique_id_for_cleanup
    
    # Final confirmation
    echo ""
    print_warning "⚠️  FINAL CONFIRMATION REQUIRED ⚠️"
    printf "Type 'DELETE' (in capitals) to confirm complete ecosystem cleanup: "
    read -r confirmation
    
    if [ "$confirmation" != "DELETE" ]; then
        print_status "Cleanup cancelled by user"
        return 0
    fi
    
    print_status "Starting ecosystem cleanup..."
    echo ""
    
    # Step 1: Remove the optional AdCP reference agents (Phase 9). Must precede the AgentCore
    # cleanup, whose name filters would otherwise tear resources out from under the AdCP stacks.
    if ! cleanup_adcp_agents; then
        print_warning "⚠️  AdCP cleanup had some issues, but continuing with deployment cleanup..."
    fi

    # Step 2: Clean up AgentCore agents and resources
    if ! cleanup_agentcore_agents; then
        print_warning "⚠️  AgentCore cleanup had some issues, but continuing with deployment cleanup..."
    fi
    
    # Step 3: Remove any AdCP MCP Gateway left over from a pre-removal deployment
    cleanup_adcp_gateway

    # Step 3b: Remove the optional Quick MCP Gateway (Phase 13) if it was deployed
    cleanup_quick_gateway
    
    # Step 4: Delete data sources
    cleanup_data_sources
    
    # Step 5: Delete knowledge bases
    cleanup_knowledge_bases
    
    # Step 6: Delete vector indices
    cleanup_vector_indices
    
    # Step 7: Empty synthetic data bucket
    cleanup_synthetic_data_bucket
    
    # Step 8: Empty UI bucket
    cleanup_ui_bucket
    
    # Step 9: Empty generated content bucket
    cleanup_generated_content_bucket
    
    # Step 10: Delete infrastructure stack
    cleanup_infrastructure_stack
    
    # Final cleanup
    cleanup_temp_files
    
    print_success "🎉 ECOSYSTEM CLEANUP COMPLETED!"
    print_status "All resources have been successfully removed."
}

# Tear down the optional Quick MCP Gateway (Phase 13) and its Cognito resources.
#
# Does NOT delete the Cognito user pool domain. With SSO on, the core stack uses the
# domain the pool already has, so removing it here would break federated login. It
# goes with the user pool when the CloudFormation stack is deleted.
#
# The a4a-mcp-handler Lambda and its role are CloudFormation-managed (Phase 2), so
# they are removed by the infrastructure stack deletion, not here.
cleanup_quick_gateway() {
    print_step "3b. Cleaning up Quick MCP Gateway..."

    local gw_state_file="${PROJECT_ROOT}/.oauth-gw-${STACK_PREFIX}-${UNIQUE_ID}.json"
    local gateway_name="${STACK_PREFIX}-oauth-gw-${UNIQUE_ID}"
    local role_name="${STACK_PREFIX}-oauth-gw-role-${UNIQUE_ID}"
    local app_client_name="${STACK_PREFIX}-oauth-gw-client-${UNIQUE_ID}"
    local resource_server_id="${STACK_PREFIX}-oauth-gw-${UNIQUE_ID}"
    local secret_param="/${STACK_PREFIX}/quick-gateway/${UNIQUE_ID}/client-secret"

    local gateways_json found_gateway_id=""
    gateways_json=$(aws_cmd bedrock-agentcore-control list-gateways --region "$AWS_REGION" 2>/dev/null || echo '{"items":[]}')
    found_gateway_id=$(echo "$gateways_json" | $PYTHON_CMD -c "
import json, sys
try:
    data = json.load(sys.stdin)
    for gw in data.get('items', []):
        if gw.get('name', '') == '${gateway_name}':
            print(gw.get('gatewayId', ''))
            break
except Exception:
    pass
" 2>/dev/null || echo "")

    local role_exists=""
    aws_cmd iam get-role --role-name "$role_name" >/dev/null 2>&1 && role_exists="true"

    local secret_exists=""
    aws_cmd ssm get-parameter --name "$secret_param" --region "$AWS_REGION" >/dev/null 2>&1 && secret_exists="true"

    if [ -z "$found_gateway_id" ] && [ -z "$role_exists" ] && [ -z "$secret_exists" ]; then
        print_status "No Quick MCP Gateway resources found for ${STACK_PREFIX}-${UNIQUE_ID}, skipping..."
        rm -f "$gw_state_file" 2>/dev/null || true
        return 0
    fi

    print_status "Found Quick MCP Gateway resources:"
    [ -n "$found_gateway_id" ] && print_status "  - MCP Gateway: $found_gateway_id"
    [ -n "$role_exists" ] && print_status "  - IAM role: $role_name"
    [ -n "$secret_exists" ] && print_status "  - SSM parameter: $secret_param"
    print_status "  - Cognito app client and resource server (if present)"
    print_warning "  The Cognito user pool domain is NOT deleted — the UI's SSO sign-in uses it."

    if [ "$SKIP_CONFIRMATIONS" != true ] && [ "$INTERACTIVE_MODE" = true ]; then
        printf "Delete Quick MCP Gateway resources for stack ${STACK_PREFIX}-${UNIQUE_ID}? (y/N): "
        read -r response
        if [[ ! "$response" =~ ^[Yy]$ ]]; then
            print_status "Skipping Quick MCP Gateway cleanup"
            return 0
        fi
    fi

    # Targets first, then the gateway
    if [ -n "$found_gateway_id" ]; then
        local targets_json target_ids
        targets_json=$(aws_cmd bedrock-agentcore-control list-gateway-targets \
            --gateway-identifier "$found_gateway_id" --region "$AWS_REGION" 2>/dev/null || echo '{"items":[]}')
        target_ids=$(echo "$targets_json" | $PYTHON_CMD -c "
import json, sys
try:
    data = json.load(sys.stdin)
    for t in data.get('items', []):
        tid = t.get('targetId')
        if tid:
            print(tid)
except Exception:
    pass
" 2>/dev/null || echo "")
        for target_id in $target_ids; do
            print_status "Deleting gateway target: $target_id"
            aws_cmd bedrock-agentcore-control delete-gateway-target \
                --gateway-identifier "$found_gateway_id" --target-id "$target_id" \
                --region "$AWS_REGION" >/dev/null 2>&1 || \
                print_warning "  Could not delete target $target_id"
        done

        print_status "Deleting MCP Gateway: $found_gateway_id"
        aws_cmd bedrock-agentcore-control delete-gateway \
            --gateway-identifier "$found_gateway_id" --region "$AWS_REGION" >/dev/null 2>&1 || \
            print_warning "  Could not delete gateway $found_gateway_id"
    fi

    # Gateway IAM role: inline policy first, then the role
    if [ -n "$role_exists" ]; then
        print_status "Deleting IAM role: $role_name"
        aws_cmd iam delete-role-policy --role-name "$role_name" \
            --policy-name "oauth-gw-lambda-invoke" >/dev/null 2>&1 || true
        aws_cmd iam delete-role --role-name "$role_name" >/dev/null 2>&1 || \
            print_warning "  Could not delete role $role_name"
    fi

    # SSM secret
    if [ -n "$secret_exists" ]; then
        print_status "Deleting SSM parameter: $secret_param"
        aws_cmd ssm delete-parameter --name "$secret_param" --region "$AWS_REGION" >/dev/null 2>&1 || \
            print_warning "  Could not delete $secret_param"
    fi

    # Cognito app client and resource server
    local user_pool_id
    user_pool_id=$(get_stack_output "${STACK_PREFIX}-infrastructure-core" "UserPoolId")
    if [ -n "$user_pool_id" ] && [ "$user_pool_id" != "None" ]; then
        local client_id
        client_id=$(aws_cmd cognito-idp list-user-pool-clients --user-pool-id "$user_pool_id" \
            --max-results 60 --region "$AWS_REGION" 2>/dev/null | $PYTHON_CMD -c "
import json, sys
try:
    data = json.load(sys.stdin)
    for c in data.get('UserPoolClients', []):
        if c.get('ClientName') == '${app_client_name}':
            print(c.get('ClientId', ''))
            break
except Exception:
    pass
" 2>/dev/null || echo "")
        if [ -n "$client_id" ]; then
            print_status "Deleting Cognito app client: $app_client_name"
            aws_cmd cognito-idp delete-user-pool-client --user-pool-id "$user_pool_id" \
                --client-id "$client_id" --region "$AWS_REGION" >/dev/null 2>&1 || \
                print_warning "  Could not delete app client $client_id"
        fi

        print_status "Deleting Cognito resource server: $resource_server_id"
        aws_cmd cognito-idp delete-resource-server --user-pool-id "$user_pool_id" \
            --identifier "$resource_server_id" --region "$AWS_REGION" >/dev/null 2>&1 || true
    else
        print_warning "  Could not resolve the user pool; Cognito app client and resource server left in place."
    fi

    rm -f "$gw_state_file" 2>/dev/null || true
    print_success "✅ Quick MCP Gateway cleanup complete"
    return 0
}

# Tear down an AdCP MCP Gateway, its handler Lambda, IAM role, and SSM parameter.
#
# The gateway has been removed from this project, so nothing creates these any
# more. This runs on cleanup regardless, because a stack deployed before the
# removal still has them and they would otherwise be left billing.
cleanup_adcp_gateway() {
    print_step "3. Cleaning up AdCP MCP Gateway (legacy, pre-removal deployments only)..."
    
    local gateway_info_file="${PROJECT_ROOT}/.ads-gw-${STACK_PREFIX}-${UNIQUE_ID}.json"
    local gateway_name="${STACK_PREFIX}-ads-gw-${UNIQUE_ID}"
    local lambda_name="${STACK_PREFIX}-adcp-handler-${UNIQUE_ID}"
    local found_gateway=""
    local found_gateway_id=""
    
    # Query AWS directly for gateways matching our stack prefix
    print_status "Checking for MCP Gateways matching ${gateway_name}..."
    
    local gateways_json=$(aws_cmd bedrock-agentcore-control list-gateways --region "$AWS_REGION" 2>/dev/null || echo '{"items":[]}')
    
    # Find gateway matching our naming pattern
    found_gateway_id=$(echo "$gateways_json" | $PYTHON_CMD -c "
import json, sys
try:
    data = json.load(sys.stdin)
    for gw in data.get('items', []):
        if gw.get('name', '') == '${gateway_name}':
            print(gw.get('gatewayId', ''))
            break
except:
    pass
" 2>/dev/null || echo "")
    
    # Check if Lambda function exists
    local lambda_exists=""
    if aws_cmd lambda get-function --function-name "$lambda_name" --region "$AWS_REGION" > /dev/null 2>&1; then
        lambda_exists="true"
    fi
    
    # Check if IAM role exists
    local role_name="${STACK_PREFIX}-adcp-lambda-role-${UNIQUE_ID}"
    local role_exists=""
    if aws_cmd iam get-role --role-name "$role_name" > /dev/null 2>&1; then
        role_exists="true"
    fi
    
    # If nothing found, skip cleanup
    if [ -z "$found_gateway_id" ] && [ -z "$lambda_exists" ] && [ -z "$role_exists" ]; then
        print_status "No AdCP Gateway resources found for ${STACK_PREFIX}-${UNIQUE_ID}, skipping..."
        rm -f "$gateway_info_file" 2>/dev/null || true
        return 0
    fi
    
    # Show what was found
    print_status "Found AdCP Gateway resources:"
    [ -n "$found_gateway_id" ] && print_status "  - MCP Gateway: $found_gateway_id"
    [ -n "$lambda_exists" ] && print_status "  - Lambda function: $lambda_name"
    [ -n "$role_exists" ] && print_status "  - IAM role: $role_name"
    
    printf "Delete AdCP MCP Gateway resources for stack ${STACK_PREFIX}-${UNIQUE_ID}? (y/N): "
    read -r response
    if [[ ! "$response" =~ ^[Yy]$ ]]; then
        print_status "Skipping AdCP Gateway cleanup"
        return 0
    fi
    
    # Delete gateway targets first, then gateway
    if [ -n "$found_gateway_id" ]; then
        print_status "Deleting MCP Gateway targets for: $found_gateway_id"
        
        # List and delete all targets for this gateway
        local targets_json=$(aws_cmd bedrock-agentcore-control list-gateway-targets \
            --gateway-identifier "$found_gateway_id" \
            --region "$AWS_REGION" 2>/dev/null || echo '{"items":[]}')
        
        local target_ids=$(echo "$targets_json" | $PYTHON_CMD -c "
import json, sys
try:
    data = json.load(sys.stdin)
    for target in data.get('items', []):
        print(target.get('targetId', ''))
except:
    pass
" 2>/dev/null || echo "")
        
        for target_id in $target_ids; do
            if [ -n "$target_id" ]; then
                print_status "  Deleting target: $target_id"
                if aws_cmd bedrock-agentcore-control delete-gateway-target \
                    --gateway-identifier "$found_gateway_id" \
                    --target-id "$target_id" \
                    --region "$AWS_REGION" 2>/dev/null; then
                    print_success "  ✅ Target deleted: $target_id"
                else
                    print_warning "  ⚠️  Failed to delete target: $target_id"
                fi
            fi
        done
        
        # Delete the gateway
        print_status "Deleting MCP Gateway: $found_gateway_id"
        if aws_cmd bedrock-agentcore-control delete-gateway \
            --gateway-identifier "$found_gateway_id" \
            --region "$AWS_REGION" 2>/dev/null; then
            print_success "✅ MCP Gateway deleted: $found_gateway_id"
        else
            print_warning "⚠️  Failed to delete MCP Gateway: $found_gateway_id"
        fi
    fi
    
    # Delete Lambda function
    if [ -n "$lambda_exists" ]; then
        print_status "Deleting Lambda function: $lambda_name"
        if aws_cmd lambda delete-function --function-name "$lambda_name" --region "$AWS_REGION" 2>/dev/null; then
            print_success "✅ Lambda function deleted: $lambda_name"
        else
            print_warning "⚠️  Failed to delete Lambda function: $lambda_name"
        fi
    fi
    
    # Delete SSM parameter
    local ssm_param_name="/${STACK_PREFIX}/adcp_gateway/${UNIQUE_ID}"
    print_status "Deleting SSM parameter: $ssm_param_name"
    if aws_cmd ssm delete-parameter --name "$ssm_param_name" --region "$AWS_REGION" 2>/dev/null; then
        print_success "✅ SSM parameter deleted: $ssm_param_name"
    else
        print_warning "⚠️  SSM parameter not found or already deleted: $ssm_param_name"
    fi
    
    # Delete IAM role for Lambda
    if [ -n "$role_exists" ]; then
        print_status "Deleting IAM role: $role_name"
        
        # First detach policies
        local attached_policies=$(aws_cmd iam list-attached-role-policies --role-name "$role_name" --query 'AttachedPolicies[*].PolicyArn' --output text 2>/dev/null || echo "")
        for policy_arn in $attached_policies; do
            if [ -n "$policy_arn" ]; then
                aws_cmd iam detach-role-policy --role-name "$role_name" --policy-arn "$policy_arn" 2>/dev/null || true
            fi
        done
        
        # Delete inline policies
        local inline_policies=$(aws_cmd iam list-role-policies --role-name "$role_name" --query 'PolicyNames[*]' --output text 2>/dev/null || echo "")
        for policy_name in $inline_policies; do
            if [ -n "$policy_name" ]; then
                aws_cmd iam delete-role-policy --role-name "$role_name" --policy-name "$policy_name" 2>/dev/null || true
            fi
        done
        
        # Delete the role
        if aws_cmd iam delete-role --role-name "$role_name" 2>/dev/null; then
            print_success "✅ IAM role deleted: $role_name"
        else
            print_warning "⚠️  Failed to delete IAM role: $role_name"
        fi
    fi
    
    # Remove local tracking file
    rm -f "$gateway_info_file" 2>/dev/null || true
    print_success "✅ AdCP Gateway cleanup completed"
    
    return 0
}

# Tear down the optional AdCP reference agents (Phase 9) for this stack.
#
# Phase 9 hands off to external-agents/adcp/deploy_all.py, which provisions its own fleet under the
# instance prefix from derive_adcp_prefix(): two CloudFormation stacks (seller + governance
# runtimes), two toolkit-launched buyer runtimes, a Cognito pool, CloudFront + S3 for the buyer UI,
# DynamoDB tables, an execution role, a Secrets Manager secret, a KMS signing key, and the SSM
# credential parameters wire_adcp_agents.py writes. None of that is CloudFormation-managed by this
# repo and none of it matches cleanup_agentcore_agents' name filters, so without this step a
# `--cleanup` left every one of them billing. The actual deletion lives in
# scripts/cleanup_adcp_agents.py so it can also be run standalone against an orphaned prefix.
#
# Runs BEFORE cleanup_agentcore_agents on purpose: that function's substring filters also match the
# AdCP stacks' runtimes and IAM roles (both contain the stack prefix and unique id), and deleting
# those out from under CloudFormation leaves the stacks in DELETE_FAILED.
cleanup_adcp_agents() {
    print_step "1. Cleaning up AdCP reference agents (Phase 9)..."

    local adcp_prefix
    adcp_prefix=$(derive_adcp_prefix)
    if [ -z "$adcp_prefix" ]; then
        print_warning "⚠️  Could not derive an AdCP instance prefix from ${STACK_PREFIX}/${UNIQUE_ID}; skipping AdCP cleanup."
        return 0
    fi

    setup_python_environment

    local cleanup_script="${SCRIPT_DIR}/cleanup_adcp_agents.py"
    if [ ! -f "$cleanup_script" ]; then
        print_error "❌ ${cleanup_script} not found; cannot clean up the AdCP agents."
        return 1
    fi

    local common_args=(
        --prefix "$adcp_prefix"
        --region "$AWS_REGION"
        --stack-prefix "$STACK_PREFIX"
        --unique-id "$UNIQUE_ID"
        --config "${PROJECT_ROOT}/agentcore/deployment/agent/global_configuration.json"
        --manifest "$ADCP_MANIFEST"
    )
    if [ -n "$AWS_PROFILE" ]; then
        common_args+=(--profile "$AWS_PROFILE")
    fi

    # The running UI reads GLOBAL_CONFIG from DynamoDB, so unwire it there too when the table still
    # exists (it does in --cleanup-adcp; in a full --cleanup the stack deletion removes it anyway).
    local config_table
    config_table=$(get_stack_output "${STACK_PREFIX}-infrastructure-services" "AgentConfigTableName" 2>/dev/null)
    if [ -n "$config_table" ] && [ "$config_table" != "None" ]; then
        common_args+=(--dynamodb-table "$config_table")
    fi

    # Show the inventory first so the operator confirms against what is actually there.
    print_status "AdCP instance prefix: ${adcp_prefix} (derived from ${STACK_PREFIX}/${UNIQUE_ID})"
    if ! "$PYTHON_CMD" "$cleanup_script" "${common_args[@]}" --dry-run; then
        print_warning "⚠️  Could not inventory the AdCP resources; see output above."
    fi
    echo ""

    printf "Delete the AdCP reference agents and their resources for instance ${adcp_prefix}? (y/N): "
    read -r response
    if [[ ! "$response" =~ ^[Yy]$ ]]; then
        print_status "Skipping AdCP cleanup"
        return 0
    fi

    # The signing key is the one thing here that cannot be undone once its waiting period passes,
    # and the governance runtime will not start without it, so it gets its own decision.
    local kms_args=()
    printf "Also schedule the governance KMS signing key (alias/${adcp_prefix}-governance-signing) for deletion? It is unrecoverable after a 7-day window. (y/N): "
    read -r response
    if [[ "$response" =~ ^[Yy]$ ]]; then
        kms_args+=(--delete-kms-key)
    else
        print_status "Keeping the KMS key. Delete it later with:"
        print_status "  $PYTHON_CMD scripts/cleanup_adcp_agents.py --prefix $adcp_prefix --region $AWS_REGION --delete-kms-key"
    fi

    if "$PYTHON_CMD" "$cleanup_script" "${common_args[@]}" "${kms_args[@]}" --yes; then
        print_success "✅ AdCP cleanup completed"
        return 0
    fi
    print_warning "⚠️  AdCP cleanup finished with failures; see the list above. Re-run with:"
    print_warning "  $PYTHON_CMD scripts/cleanup_adcp_agents.py --prefix $adcp_prefix --region $AWS_REGION --stack-prefix $STACK_PREFIX --unique-id $UNIQUE_ID"
    return 1
}

# Function to cleanup AgentCore agents and resources
cleanup_agentcore_agents() {
    print_step "2. Cleaning up AgentCore agents and resources..."
    
    printf "Delete AgentCore agents and resources for stack ${STACK_PREFIX}-${UNIQUE_ID}? (y/N): "
    read -r response
    if [[ ! "$response" =~ ^[Yy]$ ]]; then
        print_status "Skipping AgentCore cleanup"
        return 0
    fi
    
    # Setup Python environment for AgentCore cleanup operations
    setup_python_environment
    
    print_status "Cleaning up AgentCore agents using AWS SDK..."
    
    "$VENV_PATH/bin/python" << EOF
import json
import boto3
import sys
import os
import subprocess
from botocore.exceptions import ClientError

class AgentCoreCleanup:
    """Class for cleaning up AgentCore agents and resources"""
    
    def __init__(self, region_name=None, aws_profile=None, stack_prefix=None, unique_id=None):
        """Initialize the cleanup manager"""
        if aws_profile:
            print(f"Using AWS profile: {aws_profile}")
            boto3_session = boto3.session.Session(profile_name=aws_profile)
        else:
            print("Using default AWS credentials")
            boto3_session = boto3.session.Session()
        
        self.session = boto3_session
        self.region_name = region_name or boto3_session.region_name or 'us-east-1'
        self.stack_prefix = stack_prefix or 'sim'
        self.unique_id = unique_id or ''
        print(f"Using AWS region: {self.region_name}")
        print(f"Using stack prefix: {self.stack_prefix}")
        print(f"Using unique ID: {self.unique_id}")
        
        # AWS clients
        try:
            self.agentcore_client = boto3_session.client('bedrock-agentcore-control', region_name=self.region_name)
            self.ecr_client = boto3_session.client('ecr', region_name=self.region_name)
            self.iam_client = boto3_session.client('iam', region_name=self.region_name)
            self.sts_client = boto3_session.client('sts', region_name=self.region_name)
            print("✅ AWS clients initialized successfully")
        except Exception as e:
            print(f"❌ Failed to initialize AWS clients: {e}")
            raise
    
    def list_agent_runtimes(self):
        """List all AgentCore agent runtimes"""
        try:
            response = self.agentcore_client.list_agent_runtimes()
            return response.get('agentRuntimes', [])
        except ClientError as e:
            print(f"⚠️  Error listing agent runtimes: {e}")
            return []
    
    def delete_agent_runtime(self, runtime_id, runtime_name):
        """Delete an AgentCore agent runtime"""
        try:
            print(f"  Deleting AgentCore runtime: {runtime_name} ({runtime_id})")
            self.agentcore_client.delete_agent_runtime(agentRuntimeId=runtime_id)
            print(f"  ✅ Deleted AgentCore runtime: {runtime_name}")
            return True
        except ClientError as e:
            print(f"  ❌ Failed to delete runtime {runtime_name}: {e}")
            return False
    
    def list_ecr_repositories(self):
        """List ECR repositories that match AgentCore naming pattern with stack prefix and unique ID"""
        try:
            response = self.ecr_client.describe_repositories()
            repositories = response.get('repositories', [])
            
            # Filter repositories that match AgentCore naming pattern with stack prefix and unique ID
            agentcore_repos = []
            for repo in repositories:
                repo_name = repo['repositoryName']
                # Only include repositories that contain both stack prefix and unique ID
                if (repo_name.startswith('agentcore-') and 
                    self.stack_prefix in repo_name and 
                    self.unique_id in repo_name):
                    agentcore_repos.append(repo)
            
            return agentcore_repos
        except ClientError as e:
            print(f"⚠️  Error listing ECR repositories: {e}")
            return []
    
    def delete_ecr_repository(self, repo_name):
        """Delete an ECR repository and all its images"""
        try:
            print(f"  Deleting ECR repository: {repo_name}")
            
            # First, delete all images in the repository
            try:
                images_response = self.ecr_client.list_images(repositoryName=repo_name)
                image_ids = images_response.get('imageIds', [])
                
                if image_ids:
                    print(f"    Deleting {len(image_ids)} images from repository")
                    self.ecr_client.batch_delete_image(
                        repositoryName=repo_name,
                        imageIds=image_ids
                    )
                    print(f"    ✅ Deleted {len(image_ids)} images")
            except ClientError as e:
                print(f"    ⚠️  Could not delete images: {e}")
            
            # Delete the repository
            self.ecr_client.delete_repository(
                repositoryName=repo_name,
                force=True  # Force delete even if it contains images
            )
            print(f"  ✅ Deleted ECR repository: {repo_name}")
            return True
        except ClientError as e:
            print(f"  ❌ Failed to delete ECR repository {repo_name}: {e}")
            return False
    
    def list_agentcore_iam_roles(self):
        """List IAM roles created for AgentCore agents with stack prefix and unique ID"""
        try:
            response = self.iam_client.list_roles()
            roles = response.get('Roles', [])
            
            # Filter roles that match AgentCore naming pattern with stack prefix and unique ID
            agentcore_roles = []
            for role in roles:
                role_name = role['RoleName']
                if ((role_name.startswith('AgentCoreRole-') or 'agentcore' in role_name.lower()) and 
                    self.stack_prefix in role_name and 
                    self.unique_id in role_name):
                    agentcore_roles.append(role)
            
            return agentcore_roles
        except ClientError as e:
            print(f"⚠️  Error listing IAM roles: {e}")
            return []
    
    def delete_iam_role(self, role_name):
        """Delete an IAM role and its attached policies"""
        try:
            print(f"  Deleting IAM role: {role_name}")
            
            # First, detach all attached policies
            try:
                attached_policies = self.iam_client.list_attached_role_policies(RoleName=role_name)
                for policy in attached_policies.get('AttachedPolicies', []):
                    policy_arn = policy['PolicyArn']
                    print(f"    Detaching policy: {policy_arn}")
                    self.iam_client.detach_role_policy(RoleName=role_name, PolicyArn=policy_arn)
                    
                    # If it's a custom policy we created, delete it
                    if 'ECRPolicy' in policy_arn:
                        try:
                            print(f"    Deleting custom policy: {policy_arn}")
                            self.iam_client.delete_policy(PolicyArn=policy_arn)
                            print(f"    ✅ Deleted custom policy: {policy_arn}")
                        except ClientError as e:
                            print(f"    ⚠️  Could not delete policy {policy_arn}: {e}")
            except ClientError as e:
                print(f"    ⚠️  Could not list attached policies: {e}")
            
            # Delete inline policies
            try:
                inline_policies = self.iam_client.list_role_policies(RoleName=role_name)
                for policy_name in inline_policies.get('PolicyNames', []):
                    print(f"    Deleting inline policy: {policy_name}")
                    self.iam_client.delete_role_policy(RoleName=role_name, PolicyName=policy_name)
            except ClientError as e:
                print(f"    ⚠️  Could not delete inline policies: {e}")
            
            # Delete the role
            self.iam_client.delete_role(RoleName=role_name)
            print(f"  ✅ Deleted IAM role: {role_name}")
            return True
        except ClientError as e:
            print(f"  ❌ Failed to delete IAM role {role_name}: {e}")
            return False
    
    def cleanup_docker_images(self):
        """Clean up local Docker images for AgentCore agents"""
        try:
            print("🐳 Cleaning up local Docker images...")
            
            # Check if Docker is available
            result = subprocess.run(['docker', '--version'], capture_output=True, text=True)
            if result.returncode != 0:
                print("  ⚠️  Docker not available, skipping local image cleanup")
                return True
            
            # List Docker images that match AgentCore pattern
            result = subprocess.run(['docker', 'images', '--format', 'table {{.Repository}}:{{.Tag}}'], 
                                  capture_output=True, text=True)
            
            if result.returncode == 0:
                images = result.stdout.strip().split('\\n')[1:]  # Skip header
                agentcore_images = []
                
                for image in images:
                    if (image and 'agentcore-' in image and 
                        self.stack_prefix in image and 
                        self.unique_id in image):
                        agentcore_images.append(image)
                
                if agentcore_images:
                    print(f"  Found {len(agentcore_images)} AgentCore Docker images to remove")
                    for image in agentcore_images:
                        print(f"    Removing Docker image: {image}")
                        remove_result = subprocess.run(['docker', 'rmi', '-f', image], 
                                                     capture_output=True, text=True)
                        if remove_result.returncode == 0:
                            print(f"    ✅ Removed Docker image: {image}")
                        else:
                            print(f"    ⚠️  Could not remove Docker image {image}: {remove_result.stderr}")
                else:
                    print("  No AgentCore Docker images found")
            else:
                print("  ⚠️  Could not list Docker images")
            
            return True
        except Exception as e:
            print(f"  ⚠️  Error cleaning up Docker images: {e}")
            return True  # Don't fail the entire cleanup for Docker issues
    
    def cleanup_all_agentcore_resources(self):
        """Clean up all AgentCore resources"""
        success = True
        
        print("🧹 Starting comprehensive AgentCore cleanup...")
        
        # 1. Delete AgentCore agent runtimes
        print("\\n1️⃣  Deleting AgentCore agent runtimes...")
        runtimes = self.list_agent_runtimes()
        
        if runtimes:
            filtered_runtimes = []
            for runtime in runtimes:
                runtime_name = runtime['agentRuntimeName']
                # Filter by both stack prefix and unique ID
                if (self.stack_prefix in runtime_name and self.unique_id in runtime_name):
                    filtered_runtimes.append(runtime)
                else:
                    print(f"  Skipping runtime {runtime_name} (doesn't match {self.stack_prefix}-{self.unique_id})")
            
            if filtered_runtimes:
                print(f"  Found {len(filtered_runtimes)} matching AgentCore runtimes to delete")
                for runtime in filtered_runtimes:
                    runtime_id = runtime['agentRuntimeId']
                    runtime_name = runtime['agentRuntimeName']
                    
                    if not self.delete_agent_runtime(runtime_id, runtime_name):
                        print(f"  ⚠️  Failed to delete runtime {runtime_name}, but continuing...")
                        # Don't fail the entire cleanup for individual runtime failures
            else:
                print(f"  No AgentCore runtimes found matching {self.stack_prefix}-{self.unique_id}")
        else:
            print("  No AgentCore runtimes found")
        
        # 2. Delete ECR repositories
        print("\\n2️⃣  Deleting ECR repositories...")
        repositories = self.list_ecr_repositories()
        
        if repositories:
            print(f"  Found {len(repositories)} matching ECR repositories to delete")
            for repo in repositories:
                repo_name = repo['repositoryName']
                if not self.delete_ecr_repository(repo_name):
                    print(f"  ⚠️  Failed to delete ECR repository {repo_name}, but continuing...")
                    # Don't fail the entire cleanup for individual repository failures
        else:
            print(f"  No AgentCore ECR repositories found matching {self.stack_prefix}-{self.unique_id}")
        
        # 3. Delete IAM roles
        print("\\n3️⃣  Deleting IAM roles...")
        roles = self.list_agentcore_iam_roles()
        
        if roles:
            print(f"  Found {len(roles)} matching IAM roles to delete")
            for role in roles:
                role_name = role['RoleName']
                if not self.delete_iam_role(role_name):
                    print(f"  ⚠️  Failed to delete IAM role {role_name}, but continuing...")
                    # Don't fail the entire cleanup for individual role failures
        else:
            print(f"  No AgentCore IAM roles found matching {self.stack_prefix}-{self.unique_id}")
        
        # 4. Clean up Docker images
        print("\\n4️⃣  Cleaning up Docker images...")
        if not self.cleanup_docker_images():
            print("  ⚠️  Docker cleanup had issues, but continuing...")
            # Don't fail the entire cleanup for Docker issues
        
        print("\\n✅ AgentCore cleanup completed (some individual failures may have occurred)")
        return True  # Always return success since we handle individual failures gracefully

# Initialize cleanup manager
try:
    cleanup_manager = AgentCoreCleanup(
        region_name='${AWS_REGION}',
        aws_profile='${AWS_PROFILE}' if '${AWS_PROFILE}' else None,
        stack_prefix='${STACK_PREFIX}',
        unique_id='${UNIQUE_ID}'
    )
    
    # Clean up all AgentCore resources
    success = cleanup_manager.cleanup_all_agentcore_resources()
    
    if success:
        print("\\n✅ AgentCore cleanup completed successfully")
        sys.exit(0)
    else:
        print("\\n⚠️  Some AgentCore resource cleanups failed, but cleanup completed")
        sys.exit(0)  # Don't fail the script for individual cleanup failures
    
except Exception as e:
    print(f"❌ Error during AgentCore cleanup: {e}")
    print("Continuing with deployment script...")
    sys.exit(0)  # Don't fail the entire deployment for cleanup issues
EOF
    
    # Always return success since we handle failures gracefully
    return 0
    if [ $? -eq 0 ]; then
        print_success "✅ AgentCore agents and resources cleaned up successfully"
    else
        print_warning "⚠️ Some AgentCore resources may not have been cleaned up completely"
        print_status "You may need to manually clean up remaining AgentCore resources in the AWS console"
    fi
}

# Function to cleanup data sources
cleanup_data_sources() {
    print_step "4. Cleaning up knowledge base data sources..."
    
    printf "Delete all knowledge base data sources? (y/N): "
    read -r response
    if [[ ! "$response" =~ ^[Yy]$ ]]; then
        print_status "Skipping data sources cleanup"
        return 0
    fi
    
    # List and delete data source stacks
    local stacks=$(aws_cmd cloudformation list-stacks \
        --region "$AWS_REGION" \
        --stack-status-filter CREATE_COMPLETE UPDATE_COMPLETE UPDATE_ROLLBACK_COMPLETE DELETE_FAILED \
        --query "StackSummaries[?contains(StackName, '${STACK_PREFIX}-') && contains(StackName, '-ds')].StackName" \
        --output text 2>/dev/null)
    
    if [ -n "$stacks" ] && [ "$stacks" != "None" ]; then
        print_status "Found data source stacks:"
        for stack in $stacks; do
            print_status "  - $stack"
            
            # First, disable termination protection if enabled
            print_status "  Checking termination protection..."
            local termination_protection=$(aws_cmd cloudformation describe-stacks \
                --stack-name "$stack" \
                --region "$AWS_REGION" \
                --query 'Stacks[0].EnableTerminationProtection' \
                --output text 2>/dev/null || echo "false")
            
            if [ "$termination_protection" = "True" ] || [ "$termination_protection" = "true" ]; then
                print_status "  Disabling termination protection..."
                if aws_cmd cloudformation update-termination-protection \
                    --stack-name "$stack" \
                    --no-enable-termination-protection \
                    --region "$AWS_REGION" 2>/dev/null; then
                    print_status "  ✅ Termination protection disabled"
                else
                    print_warning "  ⚠️  Could not disable termination protection, attempting delete anyway..."
                fi
            fi
            
            # Now delete the stack
            print_status "  Deleting data source stack: $stack"
            local stack_status=$(get_stack_status "$stack")
            local delete_cmd="aws_cmd cloudformation delete-stack --stack-name $stack --region $AWS_REGION"
            
            if [ "$stack_status" = "DELETE_FAILED" ]; then
                delete_cmd="$delete_cmd --deletion-mode FORCE_DELETE_STACK"
                print_status "  Using FORCE_DELETE_STACK mode for DELETE_FAILED stack"
            fi
            
            if eval "$delete_cmd"; then
                print_status "  ✅ Delete initiated for: $stack"
            else
                print_warning "  ⚠️  Failed to delete stack: $stack"
            fi
        done
        print_success "✅ Data sources cleanup initiated"
    else
        print_status "No data source stacks found"
    fi
}

# Function to cleanup knowledge bases
cleanup_knowledge_bases() {
    print_step "5. Cleaning up knowledge bases..."
    
    printf "Delete all knowledge bases? (y/N): "
    read -r response
    if [[ ! "$response" =~ ^[Yy]$ ]]; then
        print_status "Skipping knowledge bases cleanup"
        return 0
    fi
    
    # List and delete knowledge base stacks
    local stacks=$(aws_cmd cloudformation list-stacks \
        --region "$AWS_REGION" \
        --stack-status-filter CREATE_COMPLETE UPDATE_COMPLETE UPDATE_ROLLBACK_COMPLETE DELETE_FAILED \
        --query "StackSummaries[?contains(StackName, '${STACK_PREFIX}-') && contains(StackName, '-kb')].StackName" \
        --output text 2>/dev/null)
    
    if [ -n "$stacks" ] && [ "$stacks" != "None" ]; then
        for stack in $stacks; do
            print_status "Processing KB stack: $stack"
            
            # First, disable termination protection if enabled
            print_status "  Checking termination protection..."
            local termination_protection=$(aws_cmd cloudformation describe-stacks \
                --stack-name "$stack" \
                --region "$AWS_REGION" \
                --query 'Stacks[0].EnableTerminationProtection' \
                --output text 2>/dev/null || echo "false")
            
            if [ "$termination_protection" = "True" ] || [ "$termination_protection" = "true" ]; then
                print_status "  Disabling termination protection..."
                if aws_cmd cloudformation update-termination-protection \
                    --stack-name "$stack" \
                    --no-enable-termination-protection \
                    --region "$AWS_REGION" 2>/dev/null; then
                    print_status "  ✅ Termination protection disabled"
                else
                    print_warning "  ⚠️  Could not disable termination protection, attempting delete anyway..."
                fi
            fi
            
            # Now delete the stack
            print_status "  Deleting KB stack: $stack"
            local stack_status=$(get_stack_status "$stack")
            local delete_cmd="aws_cmd cloudformation delete-stack --stack-name $stack --region $AWS_REGION"
            
            if [ "$stack_status" = "DELETE_FAILED" ]; then
                delete_cmd="$delete_cmd --deletion-mode FORCE_DELETE_STACK"
                print_status "  Using FORCE_DELETE_STACK mode for DELETE_FAILED stack"
            fi
            
            if eval "$delete_cmd"; then
                print_status "  ✅ Delete initiated for: $stack"
            else
                print_warning "  ⚠️  Failed to delete stack: $stack"
            fi
        done
        print_success "✅ Knowledge base cleanup initiated"
    else
        print_status "No Knowledge base stacks found"
    fi
}

# Function to cleanup vector indices
cleanup_vector_indices() {
    print_step "6. Cleaning up OpenSearch vector indices..."
    
    local kb_config_file="${PROJECT_ROOT}/cloudformation/generic-configs/knowledgebases/knowledgebases-with-datasources.json"
    
    if [ ! -f "$kb_config_file" ]; then
        print_warning "Knowledge bases config not found, skipping vector indices cleanup"
        return 0
    fi
    
    printf "Delete all OpenSearch vector indices? (y/N): "
    read -r response
    if [[ ! "$response" =~ ^[Yy]$ ]]; then
        print_status "Skipping vector indices cleanup"
        return 0
    fi
    
    # Get OpenSearch collection ID from core infrastructure stack
    local infrastructure_core_stack="${STACK_PREFIX}-infrastructure-core"
    local opensearch_collection_arn=$(get_stack_output "$infrastructure_core_stack" "OpenSearchCollectionArn")
    
    if [ -n "$opensearch_collection_arn" ] && [ "$opensearch_collection_arn" != "None" ]; then
        local collection_id=$(echo "$opensearch_collection_arn" | sed 's|.*/||')
        
        # Extract index names and delete them
        local index_script="${SCRIPT_DIR}/create_vector_indices.py"
        if [ -f "$index_script" ]; then
            # Setup Python environment for cleanup operations
            setup_python_environment
            
            local index_names=$($PYTHON_CMD -c "
import json
with open('${kb_config_file}', 'r') as f:
    kb_configs = json.load(f)
index_names = [kb['index_name'] for kb in kb_configs]
print(' '.join(index_names))
")
            
            local index_cmd="$PYTHON_CMD $index_script --collection-id $collection_id --region $AWS_REGION --action cleanup --indexes $index_names --stack-prefix $STACK_PREFIX"
            
            if [ -n "$AWS_PROFILE" ]; then
                index_cmd="$index_cmd --profile $AWS_PROFILE"
            fi
            
            print_status "Deleting vector indices: $index_names"
            if eval "$index_cmd"; then
                print_success "✅ Vector indices cleanup completed"
            else
                print_warning "⚠️  Some vector indices may not have been deleted"
            fi
        else
            print_warning "Vector index script not found, skipping indices cleanup"
        fi
    else
        print_warning "OpenSearch collection not found, skipping indices cleanup"
    fi
}

# Function to cleanup synthetic data bucket
cleanup_synthetic_data_bucket() {
    print_step "7. Cleaning up synthetic data bucket..."
    
    local infrastructure_core_stack="${STACK_PREFIX}-infrastructure-core"
    local data_bucket=$(get_stack_output "$infrastructure_core_stack" "SyntheticDataBucketName")
    
    if [ -z "$data_bucket" ] || [ "$data_bucket" = "None" ]; then
        print_warning "Synthetic data bucket not found, skipping"
        return 0
    fi
    
    printf "Empty synthetic data bucket ($data_bucket)? (y/N): "
    read -r response
    if [[ ! "$response" =~ ^[Yy]$ ]]; then
        print_status "Skipping synthetic data bucket cleanup"
        return 0
    fi
    
    print_status "Emptying synthetic data bucket: $data_bucket"
    
    # Delete all objects and versions
    aws_cmd s3 rm "s3://$data_bucket" --recursive --region "$AWS_REGION" 2>/dev/null || true
    
    # Delete any versioned objects
    aws_cmd s3api delete-objects \
        --bucket "$data_bucket" \
        --delete "$(aws_cmd s3api list-object-versions \
            --bucket "$data_bucket" \
            --region "$AWS_REGION" \
            --output json \
            --query '{Objects: Versions[].{Key:Key,VersionId:VersionId}}' 2>/dev/null)" \
        --region "$AWS_REGION" 2>/dev/null || true
    
    print_success "✅ Synthetic data bucket emptied"
}

# Function to cleanup UI bucket
cleanup_ui_bucket() {
    print_step "8. Cleaning up UI bucket..."
    
    local infrastructure_core_stack="${STACK_PREFIX}-infrastructure-core"
    local ui_bucket=$(get_stack_output "$infrastructure_core_stack" "UIBucketName")
    
    if [ -z "$ui_bucket" ] || [ "$ui_bucket" = "None" ]; then
        print_warning "UI bucket not found, skipping"
        return 0
    fi
    
    printf "Empty UI bucket ($ui_bucket)? (y/N): "
    read -r response
    if [[ ! "$response" =~ ^[Yy]$ ]]; then
        print_status "Skipping UI bucket cleanup"
        return 0
    fi
    
    print_status "Emptying UI bucket (preserving config-versions): $ui_bucket"
    
    # Delete all objects except config-versions folder
    # First, get list of all objects
    local all_objects=$(aws_cmd s3api list-objects-v2 --bucket "$ui_bucket" --region "$AWS_REGION" --query 'Contents[?!starts_with(Key, `config-versions/`)].Key' --output text 2>/dev/null || echo "")
    
    if [ -n "$all_objects" ] && [ "$all_objects" != "None" ]; then
        # Delete objects that are not in config-versions folder
        for obj in $all_objects; do
            if [[ "$obj" != config-versions/* ]]; then
                aws_cmd s3 rm "s3://$ui_bucket/$obj" --region "$AWS_REGION" 2>/dev/null || true
            fi
        done
        print_status "Deleted UI bucket contents (preserved config-versions folder)"
    else
        print_status "UI bucket is already empty or contains only config-versions"
    fi
    
    print_success "✅ UI bucket cleaned (config-versions preserved)"
}

# Function to cleanup generated content bucket
cleanup_generated_content_bucket() {
    print_step "9. Cleaning up generated content bucket..."
    
    local infrastructure_services_stack="${STACK_PREFIX}-infrastructure-services"
    local content_bucket=$(get_stack_output "$infrastructure_services_stack" "GeneratedContentBucketName")
    
    if [ -z "$content_bucket" ] || [ "$content_bucket" = "None" ]; then
        print_warning "Generated content bucket not found, skipping"
        return 0
    fi
    
    printf "Empty generated content bucket ($content_bucket)? (y/N): "
    read -r response
    if [[ ! "$response" =~ ^[Yy]$ ]]; then
        print_status "Skipping generated content bucket cleanup"
        return 0
    fi
    
    print_status "Emptying generated content bucket: $content_bucket"
    
    # Delete all objects
    aws_cmd s3 rm "s3://$content_bucket" --recursive --region "$AWS_REGION" 2>/dev/null || true
    
    print_success "✅ Generated content bucket emptied"
}

# Function to cleanup infrastructure stack
cleanup_infrastructure_stack() {
    print_step "10. Cleaning up infrastructure stacks..."
    
    local infrastructure_core_stack="${STACK_PREFIX}-infrastructure-core"
    local infrastructure_services_stack="${STACK_PREFIX}-infrastructure-services"
    
    printf "Delete infrastructure stacks (core and services)? (y/N): "
    read -r response
    if [[ ! "$response" =~ ^[Yy]$ ]]; then
        print_status "Skipping infrastructure stacks cleanup"
        return 0
    fi
    
    # Wait for other stacks to be deleted first
    print_status "Waiting 30 seconds for dependent stacks to be deleted..."
    sleep 30
    
    # Delete services stack first (it depends on core stack)
    print_status "Deleting services infrastructure stack: $infrastructure_services_stack"
    local services_stack_status=$(get_stack_status "$infrastructure_services_stack")
    local services_delete_cmd="aws_cmd cloudformation delete-stack --stack-name $infrastructure_services_stack --region $AWS_REGION"
    
    if [ "$services_stack_status" = "DELETE_FAILED" ]; then
        services_delete_cmd="$services_delete_cmd --deletion-mode FORCE_DELETE_STACK"
        print_status "Using FORCE_DELETE_STACK mode for DELETE_FAILED services stack"
    fi
    
    eval "$services_delete_cmd"
    
    print_status "Waiting for services stack deletion to complete..."
    aws_cmd cloudformation wait stack-delete-complete --stack-name "$infrastructure_services_stack" --region "$AWS_REGION"
    
    # Delete core stack second
    print_status "Deleting core infrastructure stack: $infrastructure_core_stack"
    local core_stack_status=$(get_stack_status "$infrastructure_core_stack")
    local core_delete_cmd="aws_cmd cloudformation delete-stack --stack-name $infrastructure_core_stack --region $AWS_REGION"
    
    if [ "$core_stack_status" = "DELETE_FAILED" ]; then
        core_delete_cmd="$core_delete_cmd --deletion-mode FORCE_DELETE_STACK"
        print_status "Using FORCE_DELETE_STACK mode for DELETE_FAILED core stack"
    fi
    
    eval "$core_delete_cmd"
    
    print_status "Waiting for core stack deletion to complete..."
    aws_cmd cloudformation wait stack-delete-complete --stack-name "$infrastructure_core_stack" --region "$AWS_REGION"
    
    print_success "✅ Infrastructure stacks deleted"
}

# Function to cleanup temporary files
cleanup_temp_files() {
    print_step "11. Cleaning up temporary files..."
    
    printf "Delete temporary deployment files? (y/N): "
    read -r response
    if [[ ! "$response" =~ ^[Yy]$ ]]; then
        print_status "Skipping temporary files cleanup"
        return 0
    fi
    
    # Remove temporary files
    local files_to_remove=(
        "${PROJECT_ROOT}/.kb-ids-${STACK_PREFIX}-${UNIQUE_ID}.json"
        "${PROJECT_ROOT}/.agentcore-agents-${STACK_PREFIX}-${UNIQUE_ID}.json"
        "${PROJECT_ROOT}/.memory-record-${STACK_PREFIX}-${UNIQUE_ID}.json"
        "${PROJECT_ROOT}/.unique-id-${STACK_PREFIX}-${AWS_REGION}"
        "${PROJECT_ROOT}/.bucket-suffix-${UNIQUE_ID}-${AWS_REGION}"
    )
    
    # Also remove AgentCore-specific temporary files
    local agentcore_temp_files=(
        "${PROJECT_ROOT}/agentcore/docker/config/"
    )
    
    for file in "${files_to_remove[@]}"; do
        if [ -f "$file" ]; then
            rm -f "$file"
            print_status "Removed: $file"
        fi
    done
    
    # Clean up AgentCore temporary files and directories
    for item in "${agentcore_temp_files[@]}"; do
        if [ -d "$item" ]; then
            rm -rf "$item"
            print_status "Removed directory: $item"
        elif [ -f "$item" ]; then
            rm -f "$item"
            print_status "Removed file: $item"
        fi
    done
    
    print_success "✅ Temporary files cleaned up"
    
    # Also cleanup Python virtual environment
    cleanup_python_environment
}

# Function to parse command line arguments
parse_args() {
    while [[ $# -gt 0 ]]; do
        case $1 in
            --stack-prefix)
                STACK_PREFIX="$2"
                shift 2
                ;;
            --unique-id)
                UNIQUE_ID="$2"
                shift 2
                ;;
            --region)
                AWS_REGION="$2"
                shift 2
                ;;
            --profile)
                AWS_PROFILE="$2"
                shift 2
                ;;
            --demo-email)
                DEMO_USER_EMAIL="$2"
                shift 2
                ;;
            --image-model)
                IMAGE_GENERATION_MODEL="$2"
                shift 2
                ;;
            --resume-at)
                RESUME_AT_STEP="$2"
                shift 2
                ;;
            --local-aamp)
                LOCAL_AAMP_PATH="$2"
                shift 2
                ;;
            --aamp-branch)
                AAMP_BRANCH="$2"
                shift 2
                ;;
            --deploy-aamp)
                DEPLOY_AAMP=true
                shift
                ;;
            --deploy-adcp)
                DEPLOY_ADCP=true
                shift
                ;;
            --skip-adcp)
                DEPLOY_ADCP=false
                shift
                ;;
            --skip-aamp)
                DEPLOY_AAMP=false
                shift
                ;;
            --deploy-quick-gateway)
                DEPLOY_QUICK_GATEWAY=true
                shift
                ;;
            --skip-quick-gateway)
                DEPLOY_QUICK_GATEWAY=false
                shift
                ;;
            --sso-provider)
                SSO_PROVIDER="$2"
                shift 2
                ;;
            --sso-issuer)
                SSO_ISSUER_URL="$2"
                shift 2
                ;;
            --sso-client-id)
                SSO_CLIENT_ID="$2"
                shift 2
                ;;
            --sso-client-secret-name)
                SSO_CLIENT_SECRET_NAME="$2"
                shift 2
                ;;
            --sso-scopes)
                SSO_SCOPES="$2"
                shift 2
                ;;
            --sso-label)
                SSO_LABEL="$2"
                shift 2
                ;;
            --disable-sso)
                SSO_DISABLE=true
                shift
                ;;
            --sso-only)
                SSO_ONLY=true
                shift
                ;;
            --non-interactive)
                INTERACTIVE_MODE=false
                shift
                ;;
            --skip-confirmations)
                SKIP_CONFIRMATIONS=true
                INTERACTIVE_MODE=false
                shift
                ;;
            --cleanup)
                CLEANUP_MODE=true
                shift
                ;;
            --cleanup-adcp)
                CLEANUP_ADCP_MODE=true
                shift
                ;;
            -h|--help)
                show_usage
                exit 0
                ;;
            *)
                print_warning "Unknown argument: $1"
                shift
                ;;
        esac
    done
}

# Function to show usage
show_usage() {
    echo "Usage: $0 [OPTIONS]"
    echo ""
    echo "OPTIONS:"
    echo "  --stack-prefix PREFIX    Stack naming prefix (default: sim)"
    echo "  --unique-id ID           Use specific unique ID instead of loading from file"
    echo "  --region REGION          AWS region (default: us-east-1)"
    echo "  --profile PROFILE        AWS CLI profile to use"
    echo "  --demo-email EMAIL       Email for demo user account"
    echo "  --image-model MODEL      Image generation model ID (default: amazon.nova-canvas-v1:0)"
    echo "  --resume-at STEP         Resume deployment at specific step (1-13)"
    echo "  --local-aamp PATH        Use local IAB AAMP repos (dir containing seller-agent/ and buyer-agent/) instead of cloning"
    echo "  --aamp-branch BRANCH     Branch to checkout in IAB repos when cloning (default: main)"
    echo "  --deploy-aamp            Deploy the optional AAMP agents (Phase 8) without prompting"
    echo "  --skip-aamp              Skip the optional AAMP agents (Phase 8) without prompting"
    echo "  --deploy-adcp            Deploy the optional AdCP agents (Phase 9) without prompting"
    echo "  --skip-adcp              Skip the optional AdCP agents (Phase 9) without prompting"
    echo "  --deploy-quick-gateway   Deploy the optional Quick MCP Gateway (Phase 13) without prompting"
    echo "  --skip-quick-gateway     Skip the optional Quick MCP Gateway (Phase 13) without prompting"
    echo "  --sso-provider NAME      Name to register the OIDC identity provider under in the user pool;"
    echo "                           the SSO button sends it. Env: SSO_PROVIDER. Default: none"
    echo "  --sso-issuer URL         Issuer URL of the identity provider (https://...)."
    echo "                           Env: SSO_ISSUER_URL. Default: none"
    echo "  --sso-client-id ID       Client ID registered with the identity provider."
    echo "                           Env: SSO_CLIENT_ID. Default: none"
    echo "  --sso-client-secret-name NAME"
    echo "                           Secrets Manager secret (name or ARN) that holds the client secret"
    echo "                           as a plain string. Env: SSO_CLIENT_SECRET_NAME. Default: none"
    echo "  --sso-scopes SCOPES      Scopes requested from the identity provider. Env: SSO_SCOPES."
    echo "                           Default: 'openid email profile'"
    echo "  --sso-label LABEL        Label of the SSO button. Env: SSO_LABEL. Default: 'Sign in with SSO'"
    echo "  --disable-sso            Remove the identity provider and the SSO button. Env: SSO_DISABLE=true"
    echo "  --sso-only               Apply the SSO settings to an existing deployment: update only the"
    echo "                           core stack, then rebuild and upload the UI. Env: SSO_ONLY=true"
    echo "                           SSO turns on when the provider, issuer, client ID and secret name"
    echo "                           are all given; later runs without them keep the stack's SSO"
    echo "                           settings. See docs/SSO_SETUP_GUIDE.md"
    echo "  --non-interactive        Disable interactive prompts"
    echo "  --skip-confirmations     Skip all update confirmations (implies --non-interactive)"
    echo "  --cleanup                Run cleanup mode to delete all resources"
    echo "  --cleanup-adcp           Delete only the optional AdCP agents (Phase 9) and leave the stack running"
    echo "  -h, --help               Show this help message"
    echo ""
    echo "EXAMPLES:"
    echo "  $0                                    # Deploy with defaults"
    echo "  $0 --stack-prefix my-demo            # Deploy with custom prefix"
    echo "  $0 --unique-id abc123                # Use specific unique ID"
    echo "  $0 --region us-east-1                # Deploy in specific region"
    echo "  $0 --resume-at 5                     # Resume from step 5"
    echo "  $0 --resume-at 10                    # Resume from step 10 (Deploy AgentCore agents)"
    echo "  $0 --resume-at 7 --skip-confirmations # Resume from step 7 (DynamoDB upload) without update confirmations"
    echo "  $0 --resume-at 8 --deploy-aamp       # Deploy just the optional AAMP agents (then AgentCore + UI + warmup)"
    echo "  $0 --resume-at 9 --deploy-adcp       # Deploy just the optional AdCP agents (then AgentCore + UI + warmup)"
    echo "  $0 --resume-at 13 --deploy-quick-gateway # Deploy just the optional Quick MCP Gateway"
    echo "  $0 --sso-only --sso-provider ExampleIdP --sso-issuer https://idp.example.com \\"
    echo "     --sso-client-id <client-id> --sso-client-secret-name <secret-name>  # Turn SSO on"
    echo "  $0 --sso-only --disable-sso          # Turn SSO off"
    echo "  $0 --cleanup                         # Delete all resources"
    echo "  $0 --cleanup --unique-id abc123      # Delete resources with specific unique ID"
    echo "  $0 --cleanup-adcp --stack-prefix a4a --unique-id vn39cj  # Remove just the AdCP agents of that stack"
    echo ""
    echo "NOTES:"
    echo "  - This script automatically creates a Python virtual environment (.venv-deployment)"
    echo "  - The venv uses Python 3.12 (python3.12 or uv), override with DEPLOY_PYTHON_VERSION;"
    echo "    the AgentCore runtime container is built on the same Python version"
    echo "  - Required Python packages (boto3, botocore) are installed automatically"
    echo "  - The virtual environment is cleaned up during cleanup operations"
    echo "  - For cleanup: --unique-id is useful when running from a different directory"
    echo "    or when the .unique-id file is not available"
}

# Function to prompt for deployment type
prompt_deployment_type() {
    # A resume continues an existing deployment by definition. Treating it as clean generated a new
    # unique ID and overwrote .unique-id-<prefix>-<region>, so later phases looked for resources
    # (e.g. <prefix>-a4a-mcp-handler-<id>) that Phase 2 had created under the previous ID.
    if [ "$RESUME_AT_STEP" != "1" ]; then
        CLEAN_DEPLOYMENT=false
        print_status "Resuming at step $RESUME_AT_STEP: reusing the existing unique ID"
        return 0
    fi
    if [ "$INTERACTIVE_MODE" = true ]; then
        echo ""
        print_status "=== DEPLOYMENT TYPE ==="
        echo "Are you deploying a new clean stack? (Y/n)"
        echo "A new stack will generate a new unique ID and deploy all resources from scratch."
        echo "An existing stack will attempt to use the existing unique ID and update resources."
        echo ""
        
        read -p "Deploy new clean stack? (Y/n): " response
        case $response in
            [Nn]*)
                CLEAN_DEPLOYMENT=false
                print_status "Will attempt to use existing deployment"
                ;;
            *)
                CLEAN_DEPLOYMENT=true
                print_status "Will deploy new clean stack"
                ;;
        esac
    fi
}

# Function to prompt for image generation model
prompt_image_model() {
    if [ "$INTERACTIVE_MODE" = true ] && [ -z "$IMAGE_GENERATION_MODEL" ]; then
        echo ""
        print_status "=== IMAGE GENERATION MODEL ==="
        echo "Enter the model ID for image generation (blank for default):"
        echo "Default: amazon.nova-canvas-v1:0"
        echo "Other options: stability.sd3-5-large-v1:0, stability.stable-diffusion-xl-v1"
        echo ""
        
        read -p "Image generation model ID: " model_input
        if [ -n "$model_input" ]; then
            IMAGE_GENERATION_MODEL="$model_input"
        else
            IMAGE_GENERATION_MODEL="amazon.nova-canvas-v1:0"
        fi
    fi
    
    print_status "Using image generation model: ${IMAGE_GENERATION_MODEL:-amazon.nova-canvas-v1:0}"
}

# Function to cleanup Python virtual environment
cleanup_python_environment() {
    if [ -d "$VENV_PATH" ]; then
        print_status "Cleaning up Python virtual environment..."
        rm -rf "$VENV_PATH"
        print_success "✅ Python virtual environment cleaned up"
    fi
}

# Function to confirm deployment steps
confirm_deployment_steps() {
    print_status "=========================================="
    print_status "📋 DEPLOYMENT STEPS OVERVIEW"
    print_status "=========================================="
    echo ""
    
    local steps=(
        "Phase 1: Check and adjust AWS service quotas"
        "Phase 2: Deploy infrastructure (Core: S3, OpenSearch, Cognito; Services: Lambda, DynamoDB)"
        "Phase 3: Deploy Lambda functions and migrate visualization data"
        "Phase 4: Deploy knowledge bases with organized data sources"
        "Phase 5: Sync data sources (start ingestion jobs)"
        "Phase 6: Upload agent configurations to S3"
        "Phase 7: Upload agent configurations to DynamoDB"
        "Phase 8: Deploy AAMP agents (optional — you will be asked)"
        "Phase 9: Deploy AdCP agents (optional — you will be asked)"
        "Phase 10: Deploy AgentCore agents"
        "Phase 11: Generate UI configuration"
        "Phase 12: Warmup agent runtimes"
        "Phase 13: Deploy Quick MCP Gateway (optional — you will be asked)"
    )
    
    print_status "The following steps will be executed:"
    echo ""
    
    # The phase number comes from each label, NOT from the array index. The list happens to be
    # contiguous now, but it was not while Phase 9 was held vacant, and an index-derived number
    # mislabels every phase after any gap.
    for i in "${!steps[@]}"; do
        local step_num="${steps[$i]#Phase }"
        step_num="${step_num%%:*}"
        if [ "$step_num" -ge "$RESUME_AT_STEP" ]; then
            print_status "  ✅ ${steps[$i]}"
        else
            print_warning "  ⏭️  ${steps[$i]} (skipped - resuming at step $RESUME_AT_STEP)"
        fi
    done
    
    echo ""
    print_status "Configuration Summary:"
    print_status "  Stack Prefix: $STACK_PREFIX"
    print_status "  Unique ID: $UNIQUE_ID"
    print_status "  AWS Region: $AWS_REGION"
    print_status "  AWS Profile: ${AWS_PROFILE:-default}"
    print_status "  Demo Email: ${DEMO_USER_EMAIL:-will be prompted}"
    print_status "  Image Model: $IMAGE_GENERATION_MODEL"
    print_status "  Clean Deployment: $CLEAN_DEPLOYMENT"
    
    echo ""
    print_warning "⚠️  This deployment will create AWS resources that may incur costs."
    print_warning "⚠️  Estimated deployment time: 45-60 minutes"
    echo ""
    
    printf "Do you want to proceed with the deployment? (y/N): "
    read -r response
    if [[ ! "$response" =~ ^[Yy]$ ]]; then
        print_status "Deployment cancelled by user"
        exit 0
    fi
    
    echo ""
    print_success "🚀 Starting deployment..."
    echo ""
}

# Function to warm up agent runtimes by sending test prompts
# This helps initialize the agent containers and reduces cold start latency
warmup_agent_runtimes() {
    print_step "Step 12: Warming up agent runtimes..."
    
    local global_config_file="${PROJECT_ROOT}/agentcore/deployment/agent/global_configuration.json"
    local agentcore_info_file="${PROJECT_ROOT}/.agentcore-agents-${STACK_PREFIX}-${UNIQUE_ID}.json"
    
    # Check if global configuration exists
    if [ ! -f "$global_config_file" ]; then
        print_warning "⚠️  Global configuration file not found: $global_config_file"
        print_warning "   Skipping agent warmup"
        return 0
    fi
    
    # Check if AgentCore agents were deployed
    if [ ! -f "$agentcore_info_file" ]; then
        print_warning "⚠️  AgentCore deployment info not found: $agentcore_info_file"
        print_warning "   Skipping agent warmup"
        return 0
    fi
    
    # Setup Python environment
    setup_python_environment
    
    # Warmup uses the AgentCore data-plane client (bedrock-agentcore
    # invoke_agent_runtime) via boto3 — NOT the classic Bedrock Agents SDK.
    # Ensure boto3 is new enough to expose that service client.
    if ! $PYTHON_CMD -c "import boto3; boto3.client('bedrock-agentcore', region_name='${AWS_REGION:-us-east-1}')" 2>/dev/null; then
        print_status "Upgrading boto3 to expose the AgentCore runtime client..."
        $PYTHON_CMD -m pip install --upgrade boto3 botocore --quiet
    fi
    
    print_status "Reading agent configurations and sending warmup prompts..."
    print_status "This helps reduce cold start latency for first real requests."
    
    # Use Python to extract agents and send warmup prompts.
    # Export the vars the heredoc reads via os.environ — they are plain shell
    # variables otherwise and would be empty in the Python subprocess (which
    # would make it look for ./.agentcore-agents--.json).
    #
    # boto3 reads AWS_PROFILE from the environment, so it must never be exported
    # empty — that made it look for a profile literally named "" and fail with
    # "ProfileNotFound: The config profile () could not be found", which skipped
    # every warmup (including the A2ATokenManager SSM read for the OAuth
    # runtimes) and, because the export persists, the Quick Gateway phase too.
    # main() normalizes an unset profile to "default" before any phase runs.
    export STACK_PREFIX UNIQUE_ID AWS_REGION PROJECT_ROOT
    if [ -n "${AWS_PROFILE:-}" ]; then
        export AWS_PROFILE
    else
        unset AWS_PROFILE
    fi
    local warmup_result
    warmup_result=$($PYTHON_CMD << 'WARMUP_SCRIPT'
import json
import sys
import os
import time
from concurrent.futures import ThreadPoolExecutor, as_completed

# Get environment variables
stack_prefix = os.environ.get('STACK_PREFIX', '')
unique_id = os.environ.get('UNIQUE_ID', '')
aws_region = os.environ.get('AWS_REGION', 'us-east-1')
aws_profile = os.environ.get('AWS_PROFILE', '')
project_root = os.environ.get('PROJECT_ROOT', '.')

global_config_file = f"{project_root}/agentcore/deployment/agent/global_configuration.json"
agentcore_info_file = f"{project_root}/.agentcore-agents-{stack_prefix}-{unique_id}.json"

WARMUP_PROMPT = "Hello, please respond with a brief acknowledgment that you are ready."


def load_oauth_runtime_map():
    """Map runtime ARN -> SSM path holding that runtime's inbound credentials.

    Runtimes created with a Cognito JWT authorizer reject SigV4
    invoke_agent_runtime with AccessDeniedException; they need an
    `Authorization: Bearer` token instead. The AAMP runtimes are deployed that
    way by default (AAMP_INBOUND_AUTH=oauth), and the per-agent credentials live
    at the same /{prefix}/a2a-inbound-tokens/{uid}/{AgentName} path the runtime
    handler uses.
    """
    aamp_file = f"{project_root}/.aamp-runtime-{stack_prefix}-{unique_id}.json"
    if not os.path.exists(aamp_file):
        return {}
    try:
        with open(aamp_file, "r") as f:
            aamp = json.load(f)
    except Exception as e:  # noqa: BLE001
        print(f"  ⚠️  Could not read {aamp_file}: {e}", file=sys.stderr)
        return {}

    mapping = {}
    for logical_name, entry in (aamp.get("agents") or {}).items():
        arn = (entry or {}).get("runtime_arn")
        if arn:
            mapping[arn] = f"/{stack_prefix}/a2a-inbound-tokens/{unique_id}/{logical_name}"
    return mapping


def warmup_via_bearer(agent_name, runtime_arn, session_id, ssm_path):
    """Warm up an OAuth-protected runtime using a Cognito bearer token.

    Reuses A2ATokenManager from the agent runtime so the token exchange here is
    the same one the agents use, rather than a second implementation that can
    drift from it.
    """
    try:
        try:
            import requests
        except ImportError:
            print(
                f"  ⚠️  {agent_name} warmup skipped: the `requests` package is needed for "
                f"OAuth warmup (pip install requests)",
                file=sys.stderr,
            )
            return False, agent_name
        from urllib.parse import quote

        shared_dir = os.path.join(project_root, "agentcore", "deployment", "agent", "shared")
        if shared_dir not in sys.path:
            sys.path.insert(0, shared_dir)
        from a2a_auth import A2ATokenManager

        if aws_profile:
            os.environ.setdefault("AWS_PROFILE", aws_profile)

        token, err = A2ATokenManager(region=aws_region).get_bearer_token(ssm_path)
        if err or not token:
            print(
                f"  ⚠️  {agent_name} warmup skipped: no bearer token from {ssm_path}"
                f"{' (' + str(err)[:60] + ')' if err else ''}",
                file=sys.stderr,
            )
            return False, agent_name

        endpoint = (
            f"https://bedrock-agentcore.{aws_region}.amazonaws.com/runtimes/"
            f"{quote(runtime_arn, safe='')}/invocations?qualifier=DEFAULT"
        )
        resp = requests.post(
            endpoint,
            data=json.dumps({"prompt": WARMUP_PROMPT}).encode("utf-8"),
            headers={
                "Content-Type": "application/json",
                "Authorization": f"Bearer {token}",
                "X-Amzn-Bedrock-AgentCore-Runtime-Session-Id": session_id,
            },
            timeout=120,
        )
        if resp.status_code >= 400:
            # Never echo the response body — it can carry request detail.
            print(
                f"  ⚠️  {agent_name} warmup skipped: OAuth invoke returned HTTP {resp.status_code}",
                file=sys.stderr,
            )
            return False, agent_name

        print(f"  ✅ {agent_name} warmed up successfully (OAuth bearer)", file=sys.stderr)
        return True, agent_name

    except Exception as e:  # noqa: BLE001
        print(f"  ⚠️  {agent_name} warmup skipped: {str(e)[:80]}", file=sys.stderr)
        return False, agent_name


def send_warmup_prompt(agent_name, runtime_arn, session_id, oauth_ssm_path=None):
    """Send a warmup prompt via the AgentCore runtime data-plane API.

    Uses bedrock-agentcore invoke_agent_runtime EXCLUSIVELY — never the
    classic Bedrock Agents (bedrock-agent-runtime) invoke_agent API. This
    mirrors the production invoke path in
    agent/shared/a2a_client_tools.py so warmup exercises the same code path
    the runtimes actually serve.

    Runtimes fronted by a Cognito JWT authorizer are invoked over HTTPS with a
    bearer token instead, since SigV4 is rejected for those.
    """
    # A real AgentCore runtime ARN is required to invoke. The legacy state
    # format stored the agent name instead of an ARN; we cannot invoke that,
    # so report it honestly rather than claiming a successful warmup.
    if not isinstance(runtime_arn, str) or not runtime_arn.startswith(
        "arn:aws:bedrock-agentcore:"
    ):
        print(
            f"  ⚠️  {agent_name} skipped: no AgentCore runtime ARN ({runtime_arn!r})",
            file=sys.stderr,
        )
        return False, agent_name

    if oauth_ssm_path:
        print(f"  🔄 Warming up {agent_name} (OAuth)...", file=sys.stderr)
        return warmup_via_bearer(agent_name, runtime_arn, session_id, oauth_ssm_path)

    try:
        import boto3
        from botocore.config import Config

        # Create boto3 session
        if aws_profile:
            session = boto3.Session(profile_name=aws_profile)
        else:
            session = boto3.Session()

        config = Config(
            connect_timeout=30,
            read_timeout=120,
            retries={'max_attempts': 2}
        )

        # AgentCore data-plane client (NOT bedrock-agent-runtime).
        client = session.client(
            'bedrock-agentcore',
            region_name=aws_region,
            config=config
        )

        payload = json.dumps(
            {"prompt": "Hello, please respond with a brief acknowledgment that you are ready."}
        ).encode("utf-8")

        print(f"  🔄 Warming up {agent_name}...", file=sys.stderr)

        # AgentCore runtime invoke. runtimeSessionId must be 33-256 chars.
        response = client.invoke_agent_runtime(
            agentRuntimeArn=runtime_arn,
            runtimeSessionId=session_id,
            payload=payload,
            contentType="application/json",
            accept="application/json",
        )

        # Drain the response body so the runtime actually executes the turn.
        body = response.get("response", response.get("body", b""))
        if hasattr(body, "read"):
            body.read()

        print(f"  ✅ {agent_name} warmed up successfully", file=sys.stderr)
        return True, agent_name

    except Exception as e:
        detail = str(e)
        if "AccessDeniedException" in detail:
            # The usual cause is a JWT authorizer on the runtime, which rejects
            # SigV4. Name it so the fix is obvious.
            print(
                f"  ⚠️  {agent_name} warmup skipped: SigV4 invoke denied. If this runtime "
                f"uses a Cognito JWT authorizer, its inbound credentials must be stored at "
                f"/{stack_prefix}/a2a-inbound-tokens/{unique_id}/<AgentName> for warmup to "
                f"use a bearer token.",
                file=sys.stderr,
            )
        else:
            print(f"  ⚠️  {agent_name} warmup skipped: {detail[:80]}", file=sys.stderr)
        return False, agent_name

def main():
    try:
        # Load global configuration to get agent list
        with open(global_config_file, 'r') as f:
            global_config = json.load(f)
        
        agent_configs = global_config.get('agent_configs', {})
        agent_names = list(agent_configs.keys())
        
        print(f"Found {len(agent_names)} agents in global configuration", file=sys.stderr)
        
        # Load deployed agents info
        with open(agentcore_info_file, 'r') as f:
            agentcore_info = json.load(f)
        
        if agentcore_info.get('skipped', False):
            print("AgentCore deployment was skipped, no agents to warm up", file=sys.stderr)
            return
        
        deployed_agents = agentcore_info.get('deployed_agents', [])
        
        # Build a map of deployed agent names to their runtime ARNs
        deployed_map = {}
        for agent in deployed_agents:
            if isinstance(agent, dict):
                name = agent.get('name', '')
                runtime_arn = agent.get('runtime_arn', '')
                if name and runtime_arn:
                    deployed_map[name] = runtime_arn
            elif isinstance(agent, str):
                # Old format - just agent name
                deployed_map[agent] = agent
        
        print(f"Found {len(deployed_map)} deployed agents to warm up", file=sys.stderr)
        
        if not deployed_map:
            print("No deployed agents found with runtime ARNs", file=sys.stderr)
            return
        
        # Generate unique session IDs for warmup
        import uuid
        
        # Warm up agents (limit concurrency to avoid rate limits)
        warmup_results = []
        successful = 0
        failed = 0
        
        # Runtimes behind a Cognito JWT authorizer need a bearer token, not SigV4.
        oauth_runtimes = load_oauth_runtime_map()
        if oauth_runtimes:
            print(
                f"Found {len(oauth_runtimes)} OAuth-protected runtime(s) to warm up with a bearer token",
                file=sys.stderr,
            )

        # Process agents sequentially with delays to avoid rate limits
        for agent_name, runtime_arn in deployed_map.items():
            # AgentCore requires runtimeSessionId to be 33-256 chars.
            session_id = f"warmup-{uuid.uuid4().hex}{uuid.uuid4().hex}"[:48]
            success, name = send_warmup_prompt(
                agent_name, runtime_arn, session_id, oauth_runtimes.get(runtime_arn)
            )
            
            if success:
                successful += 1
            else:
                failed += 1
            
            # Small delay between warmup calls
            time.sleep(2)
        
        print(f"\n📊 Warmup Summary:", file=sys.stderr)
        print(f"   Successful: {successful}", file=sys.stderr)
        print(f"   Skipped/Failed: {failed}", file=sys.stderr)
        
        # Output success indicator
        if successful > 0:
            print("SUCCESS")
        else:
            print("PARTIAL")
            
    except Exception as e:
        print(f"Error during warmup: {str(e)}", file=sys.stderr)
        import traceback
        traceback.print_exc(file=sys.stderr)
        print("FAILED")

if __name__ == "__main__":
    main()
WARMUP_SCRIPT
)
    
    local exit_code=$?
    
    # Export environment variables for the Python script.
    # AWS_PROFILE stays guarded: this runs after the warmup subprocess and the
    # export persists for every later phase, so exporting it empty here is what
    # broke the Quick Gateway phase with "The config profile () could not be found".
    export STACK_PREFIX
    export UNIQUE_ID
    export AWS_REGION
    if [ -n "${AWS_PROFILE:-}" ]; then
        export AWS_PROFILE
    else
        unset AWS_PROFILE
    fi
    export PROJECT_ROOT
    
    if [ "$warmup_result" = "SUCCESS" ]; then
        print_success "✅ Agent runtimes warmed up successfully"
        print_status "   Agents are now ready for faster response times"
    elif [ "$warmup_result" = "PARTIAL" ]; then
        print_warning "⚠️  Some agents could not be warmed up"
        print_status "   This is normal if agents use different invocation methods"
    else
        print_warning "⚠️  Agent warmup encountered issues"
        print_status "   Agents will still work but may have initial cold start latency"
    fi
    
    return 0
}

# Phase 8 (optional): deploy the IAB AAMP buyer & seller agents.
#
# Gates deploy_aamp_agents() behind an explicit choice, because the phase clones
# the IAB repos (or reads --local-aamp) and provisions two additional AgentCore
# runtimes that add to cost. Precedence: --deploy-aamp/--skip-aamp win outright;
# otherwise interactive runs are asked and non-interactive runs skip, matching
# how the external A2A agents step behaves.
prompt_and_deploy_aamp_agents() {
    if [ "$DEPLOY_AAMP" = "false" ]; then
        print_status "⏭️  Step 8: Skipping AAMP agents (--skip-aamp)."
        return 0
    fi

    if [ "$DEPLOY_AAMP" != "true" ]; then
        echo ""
        print_status "=========================================="
        print_status "🤝 STEP 9 (OPTIONAL): IAB AAMP Agents"
        print_status "=========================================="
        print_status "Deploys the IAB Tech Lab AAMP buyer and seller agents to their own"
        print_status "AgentCore runtimes and registers them with the AAMP agents in this stack."
        if [ -n "$LOCAL_AAMP_PATH" ]; then
            print_status "  Source: local repos at $LOCAL_AAMP_PATH"
        else
            print_status "  Source: clones the IAB seller-agent and buyer-agent repos (branch: $AAMP_BRANCH)"
        fi
        print_warning "⚠️  Provisions two additional AgentCore runtimes, which add to cost."
        print_status "Skipping is safe — the rest of the deployment does not depend on these agents."

        if [ "$INTERACTIVE_MODE" != true ] || [ "$SKIP_CONFIRMATIONS" = true ]; then
            print_status "Non-interactive mode: skipping AAMP agents."
            print_status "Deploy later with:"
            print_status "  $0 --resume-at 8 --deploy-aamp --stack-prefix $STACK_PREFIX --unique-id $UNIQUE_ID --region $AWS_REGION"
            return 0
        fi

        printf "Deploy the AAMP agents now? (y/N): "
        read -r response
        if [[ ! "$response" =~ ^[Yy]$ ]]; then
            print_status "Skipping AAMP agents."
            print_status "You can deploy them later with:"
            print_status "  $0 --resume-at 8 --deploy-aamp --stack-prefix $STACK_PREFIX --unique-id $UNIQUE_ID --region $AWS_REGION"
            return 0
        fi
    fi

    deploy_aamp_agents
}

# =============================================================================
# ---------------------------------------------------------------------------
# Phase 9 (optional): the AdCP reference agents.
#
# Three agents come up: the reference buyer (with its own UI), the reference seller, and the reference
# governance agent. Only the buyer speaks A2A, so only the buyer is wired into this repo's config —
# see aidlc-docs/construction/adcp-config-wiring/functional-design/.
#
# The subtree keeps its own Cognito pool and its own deploy driver
# (external-agents/adcp/deploy_all.py), so this phase runs that driver whole and wires the result in.
# It does not reimplement any of it, and does not drive it step by step: those step numbers are the
# subtree's own and are referenced by its docs.
#
# Runs BEFORE the AgentCore deploy at Phase 10 for the same reason AAMP does — the AgentCore agents
# read their configuration at deploy time, so a buyer wired in afterwards is absent from the config
# they loaded.
# ---------------------------------------------------------------------------
ADCP_DIR="${PROJECT_ROOT}/external-agents/adcp"
ADCP_BUYER_ENV="${ADCP_DIR}/agents/buyer/reference-buyer/.env"
ADCP_MANIFEST="${ADCP_DIR}/deployments.local.json"

# The AdCP instance prefix for this stack, echoed to stdout (empty if it cannot be derived).
#
# The AdCP subtree names EVERY resource from its own "instance prefix", so that prefix has to be
# derived from this stack rather than left to the subtree's default. Passing it explicitly is also
# what stops `resolve_prefix` falling back to whatever `deployments.local.json` happens to hold —
# a manifest copied from another checkout was silently adopted that way once, and the deploy then
# updated another project's runtimes because every name matched theirs.
#
# Derived as <STACK_PREFIX><UNIQUE_ID>, sanitised to the subtree's rule: lowercase letters and
# digits, starting with a letter, 20 characters or fewer. Including the unique id keeps two stacks
# in one account apart — dm1 and dm2 would otherwise collide on a bare stack prefix.
#
# Used by both the deploy (Phase 9) and the cleanup, which must agree or the cleanup looks for
# resources under a name that was never created.
derive_adcp_prefix() {
    local adcp_prefix
    adcp_prefix=$(printf '%s%s' "$STACK_PREFIX" "$UNIQUE_ID" \
        | tr '[:upper:]' '[:lower:]' \
        | tr -cd 'a-z0-9' \
        | cut -c1-20)
    # A leading digit is invalid there; prefix a letter rather than dropping information.
    case "$adcp_prefix" in
        [0-9]*) adcp_prefix="a${adcp_prefix}"; adcp_prefix=$(printf '%s' "$adcp_prefix" | cut -c1-20) ;;
    esac
    printf '%s' "$adcp_prefix"
}

deploy_adcp_agents() {
    print_step "Step 9: Deploying AdCP reference agents (buyer + UI, seller, governance)..."

    if [ ! -f "${ADCP_DIR}/deploy_all.py" ]; then
        print_error "❌ ${ADCP_DIR}/deploy_all.py not found — cannot deploy the AdCP agents."
        print_status "   The AdCP subtree ships with this repo, so a missing driver means an incomplete checkout."
        return 1
    fi

    local adcp_prefix
    adcp_prefix=$(derive_adcp_prefix)
    if [ -z "$adcp_prefix" ]; then
        print_error "❌ Could not derive an AdCP instance prefix from STACK_PREFIX='$STACK_PREFIX' and UNIQUE_ID='$UNIQUE_ID'."
        return 1
    fi

    print_status "  Running the AdCP deploy driver (provisions its own Cognito pool, runtimes and UI)..."
    print_status "  AdCP instance prefix: ${adcp_prefix} (derived from ${STACK_PREFIX}/${UNIQUE_ID})"
    if ! (cd "$ADCP_DIR" && $PYTHON_CMD deploy_all.py --prefix "$adcp_prefix"); then
        print_error "❌ The AdCP deploy failed. Nothing was wired into this repo's configuration."
        print_status "   Re-run just this phase:"
        print_status "     $0 --resume-at 9 --deploy-adcp --stack-prefix $STACK_PREFIX --unique-id $UNIQUE_ID --region $AWS_REGION"
        print_status "   Or drive it directly:  cd external-agents/adcp && $PYTHON_CMD deploy_all.py"
        return 1
    fi

    # Wire the deployed buyer in: two SSM credential parameters, an external_agent_configs entry on
    # CampaignAgent and MediaPlanningAgent, and the directly selectable AdCPBuyer entry. wire_adcp_agents.py is a no-op when the
    # buyer's A2A runtime ARN is absent, so a partial AdCP deploy cannot leave a config entry pointing
    # at a runtime that does not exist.
    print_status "  Wiring the AdCP buyer into the agent configuration..."
    local agent_config_dir="${PROJECT_ROOT}/agentcore/deployment/agent"
    local infrastructure_services_stack="${STACK_PREFIX}-infrastructure-services"
    local config_table
    config_table=$(get_stack_output "$infrastructure_services_stack" "AgentConfigTableName")

    local wire_args=(
        --config "${agent_config_dir}/global_configuration.json"
        --region "$AWS_REGION"
        --stack-prefix "$STACK_PREFIX"
        --unique-id "$UNIQUE_ID"
        --adcp-env "$ADCP_BUYER_ENV"
    )
    if [ -n "$config_table" ] && [ "$config_table" != "None" ]; then
        wire_args+=(--dynamodb-table "$config_table")
    else
        print_warning "  ⚠️  AgentConfig table not resolved — patching the local config only."
        print_warning "      The running UI reads DynamoDB, so it will not see the AdCP buyer until a"
        print_warning "      later phase uploads the config."
    fi
    if [ -n "$AWS_PROFILE" ]; then
        wire_args+=(--profile "$AWS_PROFILE")
    fi

    if ! $PYTHON_CMD "${SCRIPT_DIR}/wire_adcp_agents.py" "${wire_args[@]}"; then
        print_error "❌ AdCP agents deployed, but wiring them into the configuration failed."
        print_status "   The runtimes exist; only this repo's config is missing them. Re-run the wiring:"
        print_status "     $PYTHON_CMD scripts/wire_adcp_agents.py \\"
        print_status "       --config ${agent_config_dir}/global_configuration.json \\"
        print_status "       --region $AWS_REGION --stack-prefix $STACK_PREFIX --unique-id $UNIQUE_ID \\"
        print_status "       --adcp-env $ADCP_BUYER_ENV"
        return 1
    fi

    # A running AdFabricAgent caches GLOBAL_CONFIG at cold start, so writing the config is not enough
    # on its own. In a full deployment this is harmless: Phase 10 deploys the AgentCore agents after
    # this phase, and a fresh container loads the config written here. It matters when Phase 9 is run
    # alone against an already-deployed stack -- the warm container goes on using the config it started
    # with, and the AdCP buyer stays unreachable while every config check looks correct.
    #
    # Cost us real time to diagnose: an invocation kept reporting protocol=crew, and therefore kept
    # being rejected by the AdCP runtime, after the config had already been corrected.
    if [ "$RESUME_AT_STEP" -gt 1 ]; then
        print_warning "  ⚠️  A running AdFabricAgent caches its configuration at start-up."
        print_status  "      If you ran this phase on its own, the AdCP buyer will not be reachable"
        print_status  "      until that cache is refreshed. Either continue through Phase 10, which"
        print_status  "      redeploys the AgentCore agents, or send one invocation carrying"
        print_status  "      {\"refresh_cache\": true} to pick up the new configuration."
    fi

    print_success "✅ Step 9 Complete: AdCP agents deployed and wired."
    return 0
}

# Gates deploy_adcp_agents() behind an explicit choice, because the phase provisions a separate Cognito
# pool, three AgentCore runtimes and a CloudFront-hosted UI, all of which add to cost. Precedence
# matches AAMP: --deploy-adcp/--skip-adcp win outright; otherwise interactive runs are asked and
# non-interactive runs skip.
prompt_and_deploy_adcp_agents() {
    if [ "$DEPLOY_ADCP" = "false" ]; then
        print_status "⏭️  Step 9: Skipping AdCP agents (--skip-adcp)."
        return 0
    fi

    if [ "$DEPLOY_ADCP" != "true" ]; then
        echo ""
        print_status "=========================================="
        print_status "🧩 OPTIONAL: AdCP reference agents (Phase 9)"
        print_status "=========================================="
        print_status "Deploys the AdCP reference buyer (with its own UI), reference seller and"
        print_status "reference governance agent from external-agents/adcp."
        print_warning "⚠️  Provisions a separate Cognito user pool, three AgentCore runtimes and a"
        print_warning "    CloudFront-hosted UI, which add to cost."
        print_status "Skipping is safe — the rest of the deployment does not depend on these agents."
        if [ "$INTERACTIVE_MODE" != true ] || [ "$SKIP_CONFIRMATIONS" = true ]; then
            print_status "Non-interactive mode: skipping AdCP agents."
            print_status "Deploy later with:"
            print_status "  $0 --resume-at 9 --deploy-adcp --stack-prefix $STACK_PREFIX --unique-id $UNIQUE_ID --region $AWS_REGION"
            return 0
        fi
        printf "Deploy the AdCP agents now? (y/N): "
        read -r response
        if [[ ! "$response" =~ ^[Yy]$ ]]; then
            print_status "Skipping AdCP agents."
            print_status "You can deploy them later with:"
            print_status "  $0 --resume-at 9 --deploy-adcp --stack-prefix $STACK_PREFIX --unique-id $UNIQUE_ID --region $AWS_REGION"
            return 0
        fi
    fi
    deploy_adcp_agents
}

# Phase 13 (optional): Quick MCP Gateway
# =============================================================================
# Puts an AgentCore MCP Gateway in front of the a4a-mcp-handler Lambda so Amazon
# Quick Suite web, Quick Desktop, Kiro and Claude Desktop can call the agents.
#
# The Lambda itself is deployed with every stack in Phase 2 (it is in the Phase 2
# packaging list and defined in infrastructure-services.yml). Without this phase it
# has no caller and an empty GUIDANCE_RUNTIME_ARN, so it is inert.
#
# Ordering: the gateway target points at the Lambda, and the Lambda invokes the
# AgentCore runtime, so this must run after Phase 2 (Lambda) and Phase 10 (runtime).
# That is why it sits at the end rather than next to the other Lambda work.

# Resolve the deployed AdFabricAgent runtime ARN from the Phase 10 state file.
# Echoes the ARN, or nothing if it cannot be determined.
_quick_gw_runtime_arn() {
    local state_file="${PROJECT_ROOT}/.agentcore-agents-${STACK_PREFIX}-${UNIQUE_ID}.json"
    [ -f "$state_file" ] || return 0
    "${PYTHON_CMD:-python3}" -c "
import json, sys
try:
    with open('${state_file}') as f:
        data = json.load(f)
    for agent in data.get('deployed_agents') or []:
        arn = agent.get('runtime_arn')
        if arn:
            print(arn)
            break
except Exception:
    pass
" 2>/dev/null
}

# Narrow the Lambda role's InvokeAgentRuntime statement from runtime/* to the specific
# runtime ARN. The role is created by CloudFormation in Phase 2, before the runtime
# exists, so the wildcard is unavoidable at creation time — this is where it gets fixed.
_quick_gw_narrow_role_policy() {
    local runtime_arn="$1"
    local role_name="${STACK_PREFIX}-a4a-mcp-role-${UNIQUE_ID}"
    local table_name="${STACK_PREFIX}-AgentConfig-${UNIQUE_ID}"
    local log_group="/aws/lambda/${STACK_PREFIX}-a4a-mcp-handler-${UNIQUE_ID}"
    local account_id
    account_id=$(aws_cmd sts get-caller-identity --query Account --output text 2>/dev/null)
    if [ -z "$account_id" ] || [ "$account_id" = "None" ]; then
        print_warning "   Could not resolve account id; leaving the role policy at runtime/*"
        return 1
    fi

    local policy
    policy=$("${PYTHON_CMD:-python3}" -c "
import json
runtime_arn = '''${runtime_arn}'''
region = '''${AWS_REGION}'''
account = '''${account_id}'''
table = '''${table_name}'''
log_group = '''${log_group}'''
policy = {
    'Version': '2012-10-17',
    'Statement': [
        {
            'Sid': 'InvokeAgentRuntime',
            'Effect': 'Allow',
            'Action': ['bedrock-agentcore:InvokeAgentRuntime'],
            'Resource': [runtime_arn, runtime_arn + '/runtime-endpoint/*'],
        },
        {
            'Sid': 'AgentCoreMemoryRead',
            'Effect': 'Allow',
            'Action': [
                'bedrock-agentcore:GetMemory',
                'bedrock-agentcore:GetMemoryEvent',
                'bedrock-agentcore:ListMemoryEvents',
                'bedrock-agentcore:ListEvents',
                'bedrock-agentcore:SearchMemory',
            ],
            'Resource': ['arn:aws:bedrock-agentcore:%s:%s:memory/*' % (region, account)],
        },
        {
            'Sid': 'DynamoDBReadOnly',
            'Effect': 'Allow',
            'Action': ['dynamodb:GetItem', 'dynamodb:Query', 'dynamodb:Scan'],
            'Resource': [
                'arn:aws:dynamodb:%s:%s:table/%s' % (region, account, table),
                'arn:aws:dynamodb:%s:%s:table/%s/index/*' % (region, account, table),
            ],
        },
        {
            'Sid': 'CloudWatchLogs',
            'Effect': 'Allow',
            'Action': ['logs:CreateLogGroup', 'logs:CreateLogStream', 'logs:PutLogEvents'],
            'Resource': ['arn:aws:logs:%s:%s:log-group:%s:*' % (region, account, log_group)],
        },
        {
            'Sid': 'CloudWatchMetrics',
            'Effect': 'Allow',
            'Action': ['cloudwatch:PutMetricData'],
            'Resource': ['*'],
            'Condition': {'StringEquals': {'cloudwatch:namespace': 'A4A/MCPHandler'}},
        },
    ],
}
print(json.dumps(policy))
" 2>/dev/null)

    if [ -z "$policy" ]; then
        print_warning "   Could not build the narrowed policy; leaving it at runtime/*"
        return 1
    fi

    if aws_cmd iam put-role-policy \
        --role-name "$role_name" \
        --policy-name "a4a-mcp-handler-policy" \
        --policy-document "$policy" >/dev/null 2>&1; then
        print_success "   ✅ Lambda role InvokeAgentRuntime narrowed to the deployed runtime"
        return 0
    fi
    print_warning "   Could not narrow the Lambda role policy; it remains scoped to runtime/*"
    return 1
}

deploy_quick_gateway() {
    print_step "Step 13: Deploying Quick MCP Gateway..."

    local mcp_deploy_script="${PROJECT_ROOT}/agentcore/deployment/deploy_a4a_mcp_handler.py"
    local lambda_name="${STACK_PREFIX}-a4a-mcp-handler-${UNIQUE_ID}"
    # Written by deploy_a4a_mcp_handler.py's main(); also what the schema-updater mode
    # and the cleanup path read.
    local gw_state_file="${PROJECT_ROOT}/.oauth-gw-${STACK_PREFIX}-${UNIQUE_ID}.json"

    # ── Preflight ────────────────────────────────────────────────────────
    # Every check names what is missing and which phase provides it. Nothing is
    # created until all of them pass, so a failed preflight leaves no partial state.
    if [ ! -f "$mcp_deploy_script" ]; then
        print_error "❌ Gateway deploy script not found: $mcp_deploy_script"
        return 1
    fi

    local _qg_py="${PYTHON_CMD:-python3}"
    if "$_qg_py" -c "import boto3" >/dev/null 2>&1; then
        if ! "$_qg_py" -c "import boto3; boto3.client('sts').get_caller_identity()" >/dev/null 2>&1; then
            print_error "❌ AWS credentials are not resolvable by the AWS SDK (boto3)."
            print_error "   Configure credentials for the SDK's standard credential chain, then re-run this phase."
            return 1
        fi
    fi

    if ! aws_cmd lambda get-function --function-name "$lambda_name" --region "$AWS_REGION" >/dev/null 2>&1; then
        print_error "❌ Lambda not found: $lambda_name"
        print_error "   It is created in Phase 2 (Deploy infrastructure). Run Phase 2 first."
        return 1
    fi

    local runtime_arn
    runtime_arn=$(_quick_gw_runtime_arn)
    if [ -z "$runtime_arn" ]; then
        print_error "❌ Could not determine the AgentCore runtime ARN."
        print_error "   It is recorded by Phase 10 (Deploy AgentCore agents) in"
        print_error "   .agentcore-agents-${STACK_PREFIX}-${UNIQUE_ID}.json. Run Phase 10 first."
        return 1
    fi
    print_status "   Runtime: ${runtime_arn}"

    local user_pool_id
    user_pool_id=$(get_stack_output "${STACK_PREFIX}-infrastructure-core" "UserPoolId")
    if [ -z "$user_pool_id" ] || [ "$user_pool_id" = "None" ]; then
        print_error "❌ Could not resolve the Cognito user pool from stack outputs."
        print_error "   It is created in Phase 2 (Deploy infrastructure). Run Phase 2 first."
        return 1
    fi

    # ── Wire the Lambda to the runtime ───────────────────────────────────
    print_status "🔗 Wiring the Lambda to the AgentCore runtime..."
    if ! aws_cmd lambda update-function-configuration \
        --function-name "$lambda_name" \
        --environment "Variables={AGENT_CONFIG_TABLE=${STACK_PREFIX}-AgentConfig-${UNIQUE_ID},GUIDANCE_RUNTIME_ARN=${runtime_arn}}" \
        --region "$AWS_REGION" >/dev/null 2>&1; then
        print_error "❌ Could not set GUIDANCE_RUNTIME_ARN on $lambda_name."
        print_error "   No gateway was created. Fix the Lambda update and re-run this phase."
        return 1
    fi
    print_success "   ✅ GUIDANCE_RUNTIME_ARN set"

    _quick_gw_narrow_role_policy "$runtime_arn" || true

    # ── Deploy the gateway ───────────────────────────────────────────────
    print_status "🚪 Creating the OAuth MCP Gateway (Cognito CUSTOM_JWT)..."
    local gw_cmd="$_qg_py \"$mcp_deploy_script\" --mode oauth-cognito \
        --stack-prefix $STACK_PREFIX --unique-id $UNIQUE_ID --region $AWS_REGION"
    if [ -n "$AWS_PROFILE" ]; then
        gw_cmd="$gw_cmd --profile $AWS_PROFILE"
    fi

    if ! eval "$gw_cmd"; then
        print_error "❌ Quick MCP Gateway deployment failed."
        print_error "   Re-running this phase is safe — every step is idempotent."
        return 1
    fi

    print_success "✅ Quick MCP Gateway deployed"
    if [ -f "$gw_state_file" ]; then
        print_status "   Connection details: $(basename "$gw_state_file")"
    fi
    print_status "   Setup guide: docs/QUICK_SETUP_GUIDE.md"
    print_status "   Client secret is stored in SSM, not printed:"
    print_status "     aws ssm get-parameter --name /${STACK_PREFIX}/quick-gateway/${UNIQUE_ID}/client-secret --with-decryption --query Parameter.Value --output text --region $AWS_REGION"
    return 0
}

# Phase 13 (optional): gate deploy_quick_gateway() behind an explicit choice.
# Precedence matches the AAMP phase: --deploy-quick-gateway/--skip-quick-gateway win
# outright; otherwise interactive runs are asked and non-interactive runs skip.
prompt_and_deploy_quick_gateway() {
    if [ "$DEPLOY_QUICK_GATEWAY" = "false" ]; then
        print_status "⏭️  Step 13: Skipping Quick MCP Gateway (--skip-quick-gateway)."
        return 0
    fi

    if [ "$DEPLOY_QUICK_GATEWAY" != "true" ]; then
        echo ""
        print_status "=========================================="
        print_status "🚪 STEP 12 (OPTIONAL): Quick MCP Gateway"
        print_status "=========================================="
        print_status "Puts an MCP Gateway in front of the agents so Amazon Quick Suite web,"
        print_status "Quick Desktop, Kiro and Claude Desktop can call them."
        print_status "Creates: a Cognito app client and resource server, an MCP Gateway with a"
        print_status "Cognito JWT authorizer, and an IAM role for the gateway."
        print_status "Skipping is safe — nothing else in the deployment depends on it."

        if [ "$INTERACTIVE_MODE" != true ] || [ "$SKIP_CONFIRMATIONS" = true ]; then
            print_status "Non-interactive mode: skipping the Quick MCP Gateway."
            print_status "Deploy later with:"
            print_status "  $0 --resume-at 12 --deploy-quick-gateway --stack-prefix $STACK_PREFIX --unique-id $UNIQUE_ID --region $AWS_REGION"
            return 0
        fi

        printf "Deploy the Quick MCP Gateway now? (y/N): "
        read -r response
        if [[ ! "$response" =~ ^[Yy]$ ]]; then
            print_status "Skipping the Quick MCP Gateway."
            print_status "You can deploy it later with:"
            print_status "  $0 --resume-at 12 --deploy-quick-gateway --stack-prefix $STACK_PREFIX --unique-id $UNIQUE_ID --region $AWS_REGION"
            return 0
        fi
    fi

    deploy_quick_gateway
}

# Function to optionally deploy the external A2A agents
# Prompts the user at the end of deployment and, if accepted, runs
# external-agents/deploy_external_agents.py for each external agent,
# passing in the variables this script already knows (stack prefix, unique
# id, region, profile, generated-content S3 bucket, and Cognito OAuth config).
prompt_and_deploy_external_agents() {
    local deploy_script="${PROJECT_ROOT}/external-agents/deploy_external_agents.py"

    # Nothing to do if the deployer isn't present
    if [ ! -f "$deploy_script" ]; then
        return 0
    fi

    # Discover deployable external agents (subdirectories containing agentcore.json)
    local external_agents=()
    local agent_dir
    for agent_dir in "${PROJECT_ROOT}/external-agents"/*/; do
        if [ -f "${agent_dir}agentcore.json" ]; then
            external_agents+=("$(basename "$agent_dir")")
        fi
    done

    if [ ${#external_agents[@]} -eq 0 ]; then
        return 0
    fi

    echo ""
    print_status "=========================================="
    print_status "🔌 OPTIONAL: External A2A Agents"
    print_status "=========================================="
    print_status "Found ${#external_agents[@]} external agent(s): ${external_agents[*]}"
    print_status "These deploy to their own AgentCore runtimes and are invoked over the A2A protocol."
    print_warning "⚠️  Requires Docker (with buildx) running — external agents build ARM64 container images."

    # Respect non-interactive / skip-confirmations: default to NOT deploying
    if [ "$INTERACTIVE_MODE" != true ] || [ "$SKIP_CONFIRMATIONS" = true ]; then
        print_status "Non-interactive mode: skipping external agent deployment."
        print_status "Deploy later with:"
        print_status "  python external-agents/deploy_external_agents.py --agent <Name> --stack-prefix $STACK_PREFIX --unique-id $UNIQUE_ID --region $AWS_REGION"
        return 0
    fi

    printf "Deploy external A2A agents now? (y/N): "
    read -r response
    if [[ ! "$response" =~ ^[Yy]$ ]]; then
        print_status "Skipping external agent deployment."
        print_status "You can deploy them later with:"
        print_status "  python external-agents/deploy_external_agents.py --agent <Name> --stack-prefix $STACK_PREFIX --unique-id $UNIQUE_ID --region $AWS_REGION"
        return 0
    fi

    # Earlier steps (e.g. warmup) export AWS_PROFILE unconditionally, so when no
    # profile is in use it leaks into the environment as an empty string. boto3
    # and the AWS CLI then try to load a profile named "" and fail with
    # "ProfileNotFound: The config profile () could not be found". Clear it so
    # subprocesses fall back to the default credential chain.
    if [ -z "${AWS_PROFILE:-}" ]; then
        unset AWS_PROFILE
    fi

    # External agents build ARM64 images — Docker must be available and running
    if ! command -v docker &> /dev/null || ! docker info &> /dev/null 2>&1; then
        print_error "Docker is required to build external agents but is not installed/running."
        print_error "Start Docker and re-run, or deploy the external agents manually later."
        return 1
    fi

    # Ensure the deployment venv (with boto3) and $PYTHON_CMD are available
    setup_python_environment

    # Resolve the generated-content S3 bucket (used by S3-backed agents such as AdCreationAgent).
    # Passing it is harmless for agents that don't need S3 — the deployer only
    # grants bucket-scoped S3 access when an agent declares an S3 need.
    local infra_services_stack="${STACK_PREFIX}-infrastructure-services"
    local content_bucket=$(get_stack_output "$infra_services_stack" "GeneratedContentBucketName")
    if [ -n "$content_bucket" ] && [ "$content_bucket" != "None" ]; then
        print_status "Generated-content S3 bucket: $content_bucket"
    else
        content_bucket=""
        print_warning "⚠️  Could not resolve generated-content bucket — S3-backed agents (e.g. AdCreationAgent) may fail."
    fi

    # Resolve Cognito OAuth config for oauth-based external agents. setup_a2a_auth
    # exports POOL_ID/CLIENT_ID/DISCOVERY_URL; the deployer reads the A2A_* env vars.
    if setup_a2a_auth "external-agents"; then
        export A2A_DISCOVERY_URL="$DISCOVERY_URL"
        export A2A_CLIENT_ID="$CLIENT_ID"
        export A2A_POOL_ID="$POOL_ID"
        print_status "✅ Resolved Cognito OAuth config for external agents"
    else
        print_warning "⚠️  Could not resolve Cognito OAuth config — OAuth-based external agents may fail."
        print_warning "   IAM-based agents (e.g. AdCreationAgent) will still deploy."
    fi

    local deployed=()
    local failed=()

    for agent_name in "${external_agents[@]}"; do
        print_status "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        print_status "Deploying external agent: $agent_name"
        print_status "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

        # Pass through the variables this script already knows
        local cmd="$PYTHON_CMD \"$deploy_script\" --agent $agent_name --stack-prefix $STACK_PREFIX --unique-id $UNIQUE_ID --region $AWS_REGION"

        if [ -n "$content_bucket" ]; then
            cmd="$cmd --s3-bucket $content_bucket"
        fi

        if [ -n "$AWS_PROFILE" ]; then
            cmd="$cmd --profile $AWS_PROFILE"
        fi

        print_status "Running: $cmd"
        if eval "$cmd"; then
            print_success "✅ External agent deployed: $agent_name"
            deployed+=("$agent_name")
        else
            print_warning "⚠️  Failed to deploy external agent: $agent_name (continuing with others)"
            failed+=("$agent_name")
        fi
    done

    print_status "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    print_status "External Agent Deployment Summary"
    print_status "  Deployed (${#deployed[@]}): ${deployed[*]:-none}"
    if [ ${#failed[@]} -gt 0 ]; then
        print_warning "  Failed (${#failed[@]}): ${failed[*]}"
    fi
    print_status "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

    return 0
}

# Main deployment function
main() {
    # Parse command line arguments first
    parse_args "$@"
    validate_sso_inputs

    # boto3 reads AWS_DEFAULT_REGION, not AWS_REGION. Without it, a host with no
    # region in ~/.aws/config (the workshop IDE instance) sends boto3 children to
    # their own default, and bedrock_agentcore's MemoryClient defaults to us-west-2.
    if [ -n "${AWS_REGION:-}" ]; then
        export AWS_REGION
        export AWS_DEFAULT_REGION="$AWS_REGION"
    fi

    # Resolve the profile once, up front, when --profile was not passed.
    #
    # Leaving it empty used to break the phases that export AWS_PROFILE: boto3 and
    # the CLI looked for a profile named "" and failed with "ProfileNotFound: The
    # config profile () could not be found", which silently skipped every warmup
    # and broke the Quick Gateway phase. Unconditionally forcing "default" fixed
    # that but broke the opposite case — env-var credentials, an instance role, or
    # an SSO session on a machine with no "default" profile.
    #
    # So: keep it empty (and never exported) when the SDK can already resolve
    # credentials on its own, and only fall back to "default" when it cannot.
    if [ -z "${AWS_PROFILE:-}" ]; then
        unset AWS_PROFILE
        if aws sts get-caller-identity --query Account --output text >/dev/null 2>&1; then
            AWS_PROFILE=""
            print_status "No --profile given; using the credentials the AWS SDK resolves by default."
        else
            AWS_PROFILE="default"
            export AWS_PROFILE
            print_status "No --profile given and no ambient credentials; falling back to the 'default' profile."
        fi
    fi

    # Check if cleanup mode
    if [ "$CLEANUP_MODE" = true ]; then
        print_status "=========================================="
        print_status "🧹 AGENTIC ADVERTISING ECOSYSTEM CLEANUP"
        print_status "=========================================="
        echo ""
        
        print_status "Configuration:"
        print_status "  Unique id: $UNIQUE_ID"
        print_status "  Stack Prefix: $STACK_PREFIX"
        print_status "  AWS Region: $AWS_REGION"
        print_status "  AWS Profile: ${AWS_PROFILE:-default}"
        echo ""
        
        cleanup_ecosystem
        return 0
    fi

    # AdCP-only cleanup: the rest of the stack stays up. Useful after `--resume-at 9 --deploy-adcp`
    # to back the agents out again, and for instances orphaned by a --cleanup that predates the
    # AdCP step (pass the old --stack-prefix/--unique-id).
    if [ "$CLEANUP_ADCP_MODE" = true ]; then
        print_status "=========================================="
        print_status "🧹 ADCP REFERENCE AGENTS CLEANUP"
        print_status "=========================================="
        echo ""
        resolve_unique_id_for_cleanup
        print_status "Configuration:"
        print_status "  Unique id: $UNIQUE_ID"
        print_status "  Stack Prefix: $STACK_PREFIX"
        print_status "  AWS Region: $AWS_REGION"
        print_status "  AWS Profile: ${AWS_PROFILE:-default}"
        echo ""
        cleanup_adcp_agents
        return $?
    fi

    # SSO-only: the core stack's SSO settings and the UI, nothing else.
    if [ "$SSO_ONLY" = true ]; then
        run_sso_only
        return 0
    fi
    
    print_status "=========================================="
    print_status "🚀 AGENTIC ADVERTISING ECOSYSTEM DEPLOYMENT"
    print_status "=========================================="
    echo ""
    
    # Interactive prompts
    prompt_deployment_type
    prompt_image_model
    
    print_status "Configuration:"
    print_status "  Stack Prefix: $STACK_PREFIX"
    print_status "  AWS Region: $AWS_REGION"
    print_status "  Unique id: $UNIQUE_ID"
    print_status "  AWS Profile: ${AWS_PROFILE:-default}"
    print_status "  Clean Deployment: $CLEAN_DEPLOYMENT"
    print_status "  Image Model: ${IMAGE_GENERATION_MODEL:-amazon.nova-canvas-v1:0}"
    print_status "  Resume at Step: $RESUME_AT_STEP"
    echo ""
    
    # Initialize unique ID
    initialize_unique_id
    
    # Make sure the resolved config exists before any phase needs it. Runs here
    # rather than inside a phase so it also covers --resume-at.
    ensure_global_configuration
    
    # DEPLOYMENT PHASES:
    # Phase 1: Check and adjust AWS service quotas
    # Phase 2: Deploy infrastructure (Core: S3, OpenSearch, Cognito; Services: Lambda, DynamoDB)
    # Phase 3: Deploy Lambda functions and migrate visualization data
    # Phase 4: Deploy knowledge bases with organized data sources
    # Phase 5: Sync data sources (start ingestion jobs)
    # Phase 6: Upload agent configurations to S3
    # Phase 7: Upload agent configurations to DynamoDB
    # Phase 8: Deploy AAMP agents (optional, opt-in)
    # Phase 9: Deploy AdCP agents (optional, opt-in)
    # Phase 10: Deploy AgentCore agents
    # Phase 11: Generate UI configuration
    # Phase 12: Warm up agent runtimes with test prompts
    # Phase 13: Deploy Quick MCP Gateway (optional, opt-in)
    #
    # The optional external-agent phases (8, 9) run BEFORE the AgentCore deploy at 10, because the
    # AgentCore agents read their configuration at deploy time and would not see a pair deployed
    # after them.
    #
    # An earlier layout had the AdCP MCP Gateway at Phase 9. The gateway has been
    # removed: AdCP is served by the AdCP-compliant reference agents
    # AdCPBuyerAgent and AdCPSellerAgent instead. cleanup_adcp_gateway() is the
    # only gateway code left, so `--cleanup` still tears down a gateway left over
    # from an older deployment.
    
    # Pre-deployment validation
    if [ "$RESUME_AT_STEP" -le 1 ]; then
        validate_deployment_readiness
    fi
    
    # Step-by-step confirmation
    if [ "$INTERACTIVE_MODE" = true ]; then
        confirm_deployment_steps
    fi
    
    # Export environment variables for Python subprocesses
    export INTERACTIVE_MODE
    export SKIP_CONFIRMATIONS
    
    # Execute deployment steps
    if [ "$RESUME_AT_STEP" -le 1 ]; then
        check_and_adjust_service_quotas
    fi
    
    if [ "$RESUME_AT_STEP" -le 2 ]; then
        deploy_infrastructure
        
    fi
    if [ "$RESUME_AT_STEP" -le 3 ]; then
        deploy_lambda_functions
    fi
    
    if [ "$RESUME_AT_STEP" -le 4 ]; then
        deploy_knowledge_bases
    fi
    
    if [ "$RESUME_AT_STEP" -le 5 ]; then
        sync_data_sources
    fi
    
    if [ "$RESUME_AT_STEP" -le 6 ]; then
        # Patch global_configuration.json with real KB IDs from Step 4
        patch_global_config_kb_ids
        
        # Upload agent configurations BEFORE agent deployment
        # This ensures AgentCore agents load the latest instructions and visualizations from S3
        upload_agent_configurations
    fi
    
    if [ "$RESUME_AT_STEP" -le 7 ]; then
        # Upload to DynamoDB for faster access (S3 remains as fallback)
        upload_agent_configurations_to_dynamodb
        
        # Upload tab configurations to DynamoDB (skips if already exists)
        upload_tab_configurations_to_dynamodb
    fi
    
    # Phase 8 (optional): deploy the AAMP agents (IAB buyer & seller), resolve config from template
    # with their runtime ARNs, and upload to DynamoDB.
    #
    # This runs BEFORE the AgentCore agents (Phase 10), not after. AdFabricAgent and the other
    # AgentCore agents read their configuration at deploy time, so an AAMP pair deployed after them
    # is absent from the config they loaded. Ordering the optional external agents first means the
    # AgentCore deploy sees whatever exists.
    if [ "$RESUME_AT_STEP" -le 8 ]; then
        prompt_and_deploy_aamp_agents
    fi

    # Phase 9 (optional): the AdCP reference agents (buyer + its UI, seller, governance). Between
    # AAMP and the AgentCore deploy for the same reason as Phase 8.
    if [ "$RESUME_AT_STEP" -le 9 ]; then
        prompt_and_deploy_adcp_agents
    fi

    if [ "$RESUME_AT_STEP" -le 10 ]; then
        # Deploy AgentCore agents AFTER configs are uploaded and after any optional external agents
        detect_and_deploy_agentcore_agents
    fi

    if [ "$RESUME_AT_STEP" -le 11 ]; then
        generate_ui_config
    fi

    if [ "$RESUME_AT_STEP" -le 12 ]; then
        warmup_agent_runtimes
    fi

    # Phase 13: optional Quick MCP Gateway. Last because the gateway is consumed by MCP clients via
    # the setup guide, not by the UI config generated in Phase 11.
    if [ "$RESUME_AT_STEP" -le 13 ]; then
        prompt_and_deploy_quick_gateway
    fi
    
    # Optional: deploy external A2A agents (prompts the user; passes variables automatically)
    # --- TEMPORARILY BACKED OUT: AdCreationAgent + AdCPSellerAgent ---
    # The external A2A agents (AdCreationAgent, AdCPSellerAgent) are temporarily
    # disabled. The external-agents/ directory has also been renamed to
    # _external-agents/ so discovery finds nothing. To restore: uncomment the
    # call below AND rename _external-agents/ back to external-agents/.
    # prompt_and_deploy_external_agents
    
    # Final summary
    echo ""
    print_success "🎉 DEPLOYMENT COMPLETED SUCCESSFULLY!"
    print_status "=========================================="
    echo ""
    
    print_status "📋 DEPLOYMENT SUMMARY:"
    print_status "  ✅ Core Infrastructure: Deployed (S3, OpenSearch, Cognito)"
    print_status "  ✅ Services Infrastructure: Deployed (Lambda, DynamoDB)"
    print_status "  ✅ Lambda Functions: Packaged and Deployed"
    print_status "  ✅ OpenSearch Indices: Created for each Knowledge Base"
    print_status "  ✅ Knowledge Bases: Deployed with Data Sources"
    print_status "  ✅ Data Source Ingestion: Triggered"
    print_status "  ✅ Visualization Data: Migrated to DynamoDB for AgentCore agents"
    print_status "  ✅ Agent Runtimes: Warmed up for faster response times"
    
    # AAMP agents are optional (Step 8) — report only what was actually deployed
    local aamp_runtime_file="${PROJECT_ROOT}/.aamp-runtime-${STACK_PREFIX}-${UNIQUE_ID}.json"
    if [ -f "$aamp_runtime_file" ]; then
        print_status "  ✅ AAMP Agents: Deployed (IAB buyer & seller runtimes)"
    else
        print_status "  ⏭️  AAMP Agents: Not deployed (optional Step 8 — re-run with --resume-at 8 --deploy-aamp)"
    fi

    # AdCP agents are optional (Step 9). Detected from the buyer's .env holding an A2A runtime ARN,
    # not from a flag set earlier in this process: a run that resumed past Phase 9 never set the flag
    # but the agents may well be deployed. Same reasoning as the AAMP state-file check above.
    if [ -f "$ADCP_BUYER_ENV" ] && grep -q "^BUYER_AGENT_A2A_RUNTIME_ARN=arn:" "$ADCP_BUYER_ENV" 2>/dev/null; then
        print_status "  ✅ AdCP Agents: Deployed (reference buyer + UI, seller, governance)"
    else
        print_status "  ⏭️  AdCP Agents: Not deployed (optional Step 9 — re-run with --resume-at 9 --deploy-adcp)"
    fi

    # Quick MCP Gateway is optional (Step 13) — report only what was actually deployed
    local quick_gw_file="${PROJECT_ROOT}/.oauth-gw-${STACK_PREFIX}-${UNIQUE_ID}.json"
    if [ -f "$quick_gw_file" ]; then
        local quick_gw_url
        # The URL sits under oauth_gateway, with connection_config as a fallback.
        quick_gw_url=$("${PYTHON_CMD:-python3}" -c "
import json
try:
    with open('${quick_gw_file}') as f:
        d = json.load(f) or {}
    print((d.get('oauth_gateway') or {}).get('gateway_url')
          or (d.get('connection_config') or {}).get('gateway_url', ''))
except Exception:
    pass
" 2>/dev/null)
        if [ -n "$quick_gw_url" ]; then
            print_status "  ✅ Quick MCP Gateway: $quick_gw_url"
        else
            print_status "  ✅ Quick MCP Gateway: Deployed (see $(basename "$quick_gw_file"))"
        fi
        print_status "     Setup guide: docs/QUICK_SETUP_GUIDE.md"
    else
        print_status "  ⏭️  Quick MCP Gateway: Not deployed (optional Step 13 — re-run with --resume-at 13 --deploy-quick-gateway)"
    fi

    # Check if AgentCore agents were actually deployed by looking at the file
    local agentcore_info_file="${PROJECT_ROOT}/.agentcore-agents-${STACK_PREFIX}-${UNIQUE_ID}.json"
    if [ -f "$agentcore_info_file" ]; then
        local agentcore_count=$($PYTHON_CMD -c "
import json
try:
    with open('$agentcore_info_file', 'r') as f:
        data = json.load(f)
    if data.get('skipped', False):
        print('0')
    else:
        deployed_agents = data.get('deployed_agents', [])
        # Count non-empty entries (handle both old string format and new object format)
        count = 0
        for agent in deployed_agents:
            if isinstance(agent, dict) and agent.get('name'):
                count += 1
            elif isinstance(agent, str) and agent.strip():
                count += 1
        print(count)
except:
    print('0')
" 2>/dev/null || echo "0")
    fi
    
    print_status "  ✅ Tab Configurations: Copied to S3 creatives bucket"
    
    # Show memory record ID if available
    local memory_record_file="${PROJECT_ROOT}/.memory-record-${STACK_PREFIX}-${UNIQUE_ID}.json"
    if [ -f "$memory_record_file" ]; then
        local memory_record_id=$($PYTHON_CMD -c "
import json
try:
    with open('$memory_record_file', 'r') as f:
        data = json.load(f)
    print(data.get('memory_record_id', ''))
except:
    print('')
" 2>/dev/null)
        
        if [ -n "$memory_record_id" ]; then
            print_status "  ✅ AgentCore Memory Record: $memory_record_id"
        fi
    fi
    
    echo ""
    print_status "🌐 ACCESS INFORMATION:"
    local infrastructure_core_stack="${STACK_PREFIX}-infrastructure-core"
    local ui_url=$(get_stack_output "$infrastructure_core_stack" "UIUrl")
    local user_pool_id=$(get_stack_output "$infrastructure_core_stack" "UserPoolId")
    
    if [ -n "$ui_url" ] && [ "$ui_url" != "None" ]; then
        print_status "  Demo URL: $ui_url"
    fi
    
    if [ -n "$user_pool_id" ] && [ "$user_pool_id" != "None" ]; then
        print_status "  User Pool ID: $user_pool_id"
    fi
    
    if [ -n "$DEMO_USER_EMAIL" ]; then
        print_status "  Demo User Email: $DEMO_USER_EMAIL"
        
        # Get demo user password from core infrastructure stack
        local demo_user_password=$(get_stack_output "$infrastructure_core_stack" "DemoUserPassword")
        if [ -n "$demo_user_password" ] && [ "$demo_user_password" != "None" ]; then
            print_status "  Demo User Password: $demo_user_password"
            print_warning "  ⚠️  This password must be changed on first login"
        fi
    fi
    
    print_status "  Unique ID: $UNIQUE_ID"
    print_sso_setup
    
    print_status "📚 NEXT STEPS:"
    print_status "  1. Test AgentCore agents through the deployed UI or API calls"
    print_status "  2. AgentCore agents access knowledge bases directly through their handlers"
    echo ""
    print_status "=========================================="
    print_success "🚀 AGENTIC ADVERTISING ECOSYSTEM IS READY!"
    print_status "=========================================="
}

# Run main function with all arguments
main "$@"