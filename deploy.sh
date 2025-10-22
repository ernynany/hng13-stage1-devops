#!/bin/bash
#
# Automated Deployment Script (deploy.sh)
# Author: Gemini
#
# This script automates the deployment of a Dockerized application from a Git repository
# to a remote server, including Docker/Nginx setup and reverse proxy configuration.
#
################################################################################

# --- Configuration & Setup ---

# Enable strict mode: exit immediately if a command exits with a non-zero status
# Treat unset variables as an error
# Use the return value of the last command in a pipeline
set -e
set -u
IFS=$'\n\t'

# Log file setup
LOG_FILE="deploy_$(date +%Y%m%d_%H%M%S).log"
LOG_PATH="$(pwd)/$LOG_FILE"

# Required services and file checks
REQUIRED_APPS=("git" "ssh" "rsync")
VALID_DEPLOY_FILES=("Dockerfile" "docker-compose.yml")

# --- Helper Functions ---

# Function to log messages to stdout and the log file
log() {
    local type="$1"
    local message="$2"
    local timestamp=$(date +"%Y-%m-%d %H:%M:%S")
    printf "[%s] [%s] %s\n" "$timestamp" "$type" "$message" | tee -a "$LOG_PATH"
}

# Function to handle fatal errors and exit
error_exit() {
    local msg="$1"
    local code="${2:-1}"
    log "ERROR" "$msg"
    log "INFO" "Deployment failed. Check the log file at $LOG_PATH for details."
    cleanup_local
    exit "$code"
}

# Function to handle unexpected signals (e.g., Ctrl+C, script interruption)
trap_error() {
    local LAST_COMMAND="${BASH_COMMAND}"
    local EXIT_CODE=$?
    log "FATAL" "A critical error occurred (Exit Code: $EXIT_CODE) while executing: $LAST_COMMAND"
    error_exit "Script interrupted or failed unexpectedly." 128
}

# Set trap for unexpected errors
trap 'trap_error' ERR

# Function to clean up local resources (temp directory, PAT file)
cleanup_local() {
    log "INFO" "Starting local cleanup..."
    if [ -d "$PROJECT_DIR" ]; then
        log "INFO" "Removing local project directory: $PROJECT_DIR"
        rm -rf "$PROJECT_DIR" || log "WARN" "Failed to remove local project directory $PROJECT_DIR."
    fi
}

# Function to handle the --cleanup flag (remote resource removal)
handle_cleanup() {
    log "INFO" "Cleanup mode activated. Attempting to remove deployed resources on $REMOTE_USER@$REMOTE_IP."

    local remote_cleanup_commands="
        set -e
        echo 'Stopping and removing container(s) for $PROJECT_NAME...'
        # Stop and remove containers by project name
        if docker ps -a --format '{{.Names}}' | grep -q '$PROJECT_NAME'; then
            docker rm -f \$(docker ps -a --format '{{.Names}}' | grep '$PROJECT_NAME')
        fi
        
        echo 'Removing Nginx configuration...'
        if [ -f /etc/nginx/sites-available/$PROJECT_NAME.conf ]; then
            rm -f /etc/nginx/sites-available/$PROJECT_NAME.conf
        fi
        if [ -f /etc/nginx/sites-enabled/$PROJECT_NAME.conf ]; then
            rm -f /etc/nginx/sites-enabled/$PROJECT_NAME.conf
        fi
        sudo nginx -t && sudo systemctl reload nginx
        
        echo 'Removing project directory on remote server...'
        if [ -d $REMOTE_DEPLOY_DIR/$PROJECT_DIR ]; then
            rm -rf $REMOTE_DEPLOY_DIR/$PROJECT_DIR
        fi
        
        echo 'Remote cleanup finished successfully.'
    "
    
    # Execute remote cleanup
    if ! ssh -i "$SSH_KEY_PATH" "$REMOTE_USER"@"$REMOTE_IP" "$remote_cleanup_commands" 2>&1 | tee -a "$LOG_PATH"; then
        log "ERROR" "Remote cleanup failed. Check previous SSH output."
        exit 1
    fi
    log "SUCCESS" "All deployed resources for $PROJECT_NAME have been removed from the remote server."
    exit 0
}

# --- Core Logic Functions ---

# 1. Collect and Validate Parameters
get_parameters() {
    log "INFO" "--- 1. Parameter Collection ---"
    
    # Check local dependencies
    for app in "${REQUIRED_APPS[@]}"; do
        if ! command -v "$app" &> /dev/null; then
            error_exit "Required local dependency '$app' not found. Please install it." 1
        fi
    done

    # Handle --cleanup flag
    if [[ "$#" -gt 0 && "$1" == "--cleanup" ]]; then
        CLEANUP_FLAG=true
    else
        CLEANUP_FLAG=false
    fi

    read -r -p "Git Repository URL (e.g., https://github.com/user/repo.git): " REPO_URL
    if [[ -z "$REPO_URL" ]]; then error_exit "Repository URL cannot be empty." 2; fi
    
    # Extract project name from URL for directory and service names
    PROJECT_NAME=$(basename "$REPO_URL" .git)
    PROJECT_DIR="$PROJECT_NAME"

    # Set remote deployment path (convention)
    REMOTE_DEPLOY_DIR="/opt/deployments"
    
    read -r -s -p "Personal Access Token (PAT): " PAT
    echo # Newline after secret input
    if [[ -z "$PAT" ]]; then error_exit "PAT cannot be empty." 3; fi
    
    read -r -p "Branch name to deploy (default: main): " BRANCH
    BRANCH=${BRANCH:-main}

    read -r -p "Remote SSH Username: " REMOTE_USER
    if [[ -z "$REMOTE_USER" ]]; then error_exit "Remote Username cannot be empty." 4; fi

    read -r -p "Remote Server IP/Hostname: " REMOTE_IP
    if [[ -z "$REMOTE_IP" ]]; then error_exit "Remote IP cannot be empty." 5; fi

    read -r -p "Path to SSH Private Key (e.g., ~/.ssh/id_rsa): " SSH_KEY_PATH
    SSH_KEY_PATH=$(eval echo "$SSH_KEY_PATH") # Expand ~ if used
    if [[ ! -f "$SSH_KEY_PATH" ]]; then error_exit "SSH Key not found at $SSH_KEY_PATH." 6; fi
    
    read -r -p "Application Internal Container Port (e.g., 8080): " APP_PORT
    if [[ ! "$APP_PORT" =~ ^[0-9]+$ ]]; then error_exit "Application Port must be a number." 7; fi

    log "INFO" "Parameters collected. Project: $PROJECT_NAME, Branch: $BRANCH, Remote: $REMOTE_USER@$REMOTE_IP:$APP_PORT"

    if $CLEANUP_FLAG; then
        handle_cleanup
    fi
}

# 2. Clone/Pull the Repository
manage_repo() {
    log "INFO" "--- 2. Repository Management ---"
    
    local auth_url=$(echo "$REPO_URL" | sed "s|https://|https://x-access-token:$PAT@|")

    if [ -d "$PROJECT_DIR" ]; then
        log "INFO" "Repository already exists locally. Pulling latest changes."
        cd "$PROJECT_DIR" || error_exit "Failed to enter project directory $PROJECT_DIR." 8
        git pull origin "$BRANCH" || error_exit "Failed to pull changes from branch $BRANCH." 9
    else
        log "INFO" "Cloning repository $PROJECT_NAME on branch $BRANCH."
        git clone --branch "$BRANCH" "$auth_url" "$PROJECT_DIR" || error_exit "Failed to clone repository $REPO_URL." 10
        cd "$PROJECT_DIR" || error_exit "Failed to enter project directory $PROJECT_DIR." 11
    fi

    # Check out the correct branch
    git checkout "$BRANCH" || error_exit "Failed to switch to branch $BRANCH." 12

    log "SUCCESS" "Repository cloned/updated and on branch $BRANCH."
}

# 3. Verify Docker File and navigate
verify_deployment_files() {
    log "INFO" "--- 3. Verify Deployment Files ---"
    
    for file in "${VALID_DEPLOY_FILES[@]}"; do
        if [ -f "$file" ]; then
            log "SUCCESS" "Found deployment file: $file."
            DEPLOY_FILE="$file"
            if [ "$file" == "docker-compose.yml" ]; then
                DEPLOY_METHOD="COMPOSE"
            else
                DEPLOY_METHOD="DOCKER"
            fi
            return 0
        fi
    done
    error_exit "No Dockerfile or docker-compose.yml found in the repository root." 13
}


# 4. & 5. SSH and Remote Setup
prepare_remote_environment() {
    log "INFO" "--- 4. & 5. Remote Connectivity and Setup ---"

    log "INFO" "Testing SSH connectivity to $REMOTE_IP..."
    if ! ssh -i "$SSH_KEY_PATH" -q "$REMOTE_USER"@"$REMOTE_IP" exit; then
        error_exit "SSH connection failed. Check IP, user, and key path/permissions." 14
    fi
    log "SUCCESS" "SSH connection established successfully."

    # Commands to prepare the remote host
    local remote_setup_commands="
        set -e
        echo '--- Starting Remote Setup ---'
        
        # 1. Update and Install Dependencies
        sudo apt-get update -y
        if ! command -v docker &> /dev/null; then
            echo 'Installing Docker...'
            sudo apt-get install -y apt-transport-https ca-certificates curl gnupg lsb-release
            curl -fsSL https://download.docker.com/linux/ubuntu/gpg | sudo gpg --dearmor -o /usr/share/keyrings/docker-archive-keyring.gpg
            echo \"deb [arch=\$(dpkg --print-architecture) signed-by=/usr/share/keyrings/docker-archive-keyring.gpg] https://download.docker.com/linux/ubuntu \$(lsb_release -cs) stable\" | sudo tee /etc/apt/sources.list.d/docker.list > /dev/null
            sudo apt-get update -y
            sudo apt-get install -y docker-ce docker-ce-cli containerd.io
        fi

        if ! command -v docker-compose &> /dev/null; then
            echo 'Installing Docker Compose...'
            sudo apt-get install -y docker-compose
        fi

        if ! command -v nginx &> /dev/null; then
            echo 'Installing Nginx...'
            sudo apt-get install -y nginx
        fi

        # 2. Configure Docker Permissions
        if ! id -nG \"$REMOTE_USER\" | grep -qw \"docker\"; then
            echo 'Adding user $REMOTE_USER to docker group. Note: A new SSH session is often required for this to take full effect, but we continue.'
            sudo usermod -aG docker \"$REMOTE_USER\"
        fi
        
        # 3. Start Services
        sudo systemctl enable docker nginx
        sudo systemctl start docker nginx

        # 4. Confirm installation versions
        echo 'Docker version: \$(docker --version)'
        echo 'Docker Compose version: \$(docker-compose --version)'
        echo 'Nginx version: \$(nginx -v 2>&1)'
        
        # 5. Create deployment directory if it doesn't exist
        mkdir -p $REMOTE_DEPLOY_DIR
        
        echo '--- Remote Setup Finished ---'
    "
    # Execute setup commands on the remote host
    log "INFO" "Executing remote environment setup (Docker, Docker Compose, Nginx installation)..."
    if ! ssh -i "$SSH_KEY_PATH" "$REMOTE_USER"@"$REMOTE_IP" "$remote_setup_commands" 2>&1 | tee -a "$LOG_PATH"; then
        error_exit "Remote environment setup failed." 15
    fi
    log "SUCCESS" "Remote environment configured and services are running."
}

# 6. Deploy the Dockerized Application
deploy_application() {
    log "INFO" "--- 6. Deploy Dockerized Application ---"
    
    # Use rsync to transfer files efficiently
    log "INFO" "Transferring project files using rsync..."
    # rsync flags: -a (archive mode), -z (compress), -e (ssh command)
    if ! rsync -az -e "ssh -i $SSH_KEY_PATH" --exclude '.git' "$PROJECT_DIR"/ "$REMOTE_USER"@"$REMOTE_IP":"$REMOTE_DEPLOY_DIR/$PROJECT_DIR"; then
        error_exit "File transfer failed via rsync." 16
    fi
    log "SUCCESS" "Project files transferred to $REMOTE_DEPLOY_DIR/$PROJECT_DIR on remote server."

    local remote_deploy_commands=""
    local container_port_mapping="$APP_PORT:$APP_PORT"

    if [ "$DEPLOY_METHOD" == "COMPOSE" ]; then
        log "INFO" "Using Docker Compose deployment method."
        remote_deploy_commands="
            cd $REMOTE_DEPLOY_DIR/$PROJECT_DIR
            echo 'Running docker-compose down for cleanup before up...'
            docker-compose down --remove-orphans || echo 'No existing containers to remove.'
            echo 'Building and starting containers in detached mode...'
            # Use -d and --force-recreate for idempotency and reliable updates
            docker-compose up -d --build --force-recreate
            
            # Check container health (simplistic check)
            sleep 5
            CONTAINER_STATUS=\$(docker ps -f name=$PROJECT_NAME --format '{{.Status}}' | head -n 1)
            if [[ \$CONTAINER_STATUS != *Up* ]]; then
                echo 'Container deployment failed. Status: '\$CONTAINER_STATUS
                exit 1
            fi
        "
    else # DOCKER (Dockerfile) deployment
        log "INFO" "Using raw Docker deployment method."
        # Use PROJECT_NAME as the image name and container name
        remote_deploy_commands="
            cd $REMOTE_DEPLOY_DIR/$PROJECT_DIR
            echo 'Stopping and removing old container $PROJECT_NAME...'
            docker stop $PROJECT_NAME 2>/dev/null || true
            docker rm $PROJECT_NAME 2>/dev/null || true
            
            echo 'Building image $PROJECT_NAME...'
            docker build -t $PROJECT_NAME .
            
            echo 'Running container $PROJECT_NAME with port $container_port_mapping...'
            docker run -d --name $PROJECT_NAME -p $container_port_mapping $PROJECT_NAME
            
            # Check container health
            sleep 5
            CONTAINER_STATUS=\$(docker inspect -f '{{.State.Status}}' $PROJECT_NAME)
            if [[ \$CONTAINER_STATUS != 'running' ]]; then
                echo 'Container deployment failed. Status: '\$CONTAINER_STATUS
                exit 1
            fi
        "
    fi
    
    # Execute deployment commands
    log "INFO" "Executing remote build and run commands..."
    if ! ssh -i "$SSH_KEY_PATH" "$REMOTE_USER"@"$REMOTE_IP" "$remote_deploy_commands" 2>&1 | tee -a "$LOG_PATH"; then
        error_exit "Application deployment (Docker build/run) failed." 17
    fi
    log "SUCCESS" "Application container(s) deployed successfully."
}

# 7. Configure Nginx as a Reverse Proxy
configure_nginx() {
    log "INFO" "--- 7. Configure Nginx Reverse Proxy ---"

    local nginx_config="
        server {
            listen 80;
            listen [::]:80;
            server_name _; # Listen on all hostnames

            location / {
                # Proxy to the Docker container, assuming it's running on the host network or accessible via localhost
                # We use 127.0.0.1 since the docker container has published the port to the host machine.
                proxy_pass http://127.0.0.1:$APP_PORT; 
                proxy_http_version 1.1;
                proxy_set_header Upgrade \$http_upgrade;
                proxy_set_header Connection 'upgrade';
                proxy_set_header Host \$host;
                proxy_cache_bypass \$http_upgrade;
            }
            
            # Placeholder for SSL readiness - uncomment and configure later
            # listen 443 ssl http2;
            # server_name example.com;
            # ssl_certificate /etc/ssl/certs/self-signed.crt;
            # ssl_key /etc/ssl/private/self-signed.key;
        }
    "

    # Remote commands to create, enable, test, and reload Nginx config
    local remote_nginx_commands="
        set -e
        # 1. Create Nginx config file dynamically
        echo 'Creating Nginx configuration for $PROJECT_NAME...'
        echo '$nginx_config' | sudo tee /etc/nginx/sites-available/$PROJECT_NAME.conf > /dev/null

        # 2. Enable the site (Idempotent: remove existing link first)
        if [ -L /etc/nginx/sites-enabled/$PROJECT_NAME.conf ]; then
            sudo rm /etc/nginx/sites-enabled/$PROJECT_NAME.conf
        fi
        echo 'Enabling Nginx configuration...'
        sudo ln -s /etc/nginx/sites-available/$PROJECT_NAME.conf /etc/nginx/sites-enabled/

        # 3. Test config and reload Nginx
        echo 'Testing Nginx configuration...'
        sudo nginx -t

        echo 'Reloading Nginx service...'
        sudo systemctl reload nginx
        sudo systemctl status nginx --no-pager
    "
    
    # Execute Nginx commands
    log "INFO" "Executing remote Nginx configuration and reload..."
    if ! ssh -i "$SSH_KEY_PATH" "$REMOTE_USER"@"$REMOTE_IP" "$remote_nginx_commands" 2>&1 | tee -a "$LOG_PATH"; then
        error_exit "Nginx configuration or reload failed. Check /etc/nginx/sites-available/$PROJECT_NAME.conf on remote host." 18
    fi
    log "SUCCESS" "Nginx configured and reloaded successfully (Port 80 -> Container Port $APP_PORT)."
}

# 8. & 9. & 10. Final Validation, Idempotency, and Cleanup
validate_deployment() {
    log "INFO" "--- 8. Final Deployment Validation ---"
    
    local remote_validation_commands="
        set -e
        # 1. Check Docker service status
        docker info > /dev/null 2>&1 || { echo 'Docker service is not running or accessible.'; exit 1; }
        
        # 2. Check target container status
        if [ \"$DEPLOY_METHOD\" == \"COMPOSE\" ]; then
            docker-compose -f $REMOTE_DEPLOY_DIR/$PROJECT_DIR/docker-compose.yml ps --filter state=running | grep -q 'Up' || { echo 'Docker Compose container not running.'; exit 1; }
        else
            docker inspect -f '{{.State.Status}}' $PROJECT_NAME | grep -q 'running' || { echo 'Docker container $PROJECT_NAME not running.'; exit 1; }
        fi
        
        # 3. Check Nginx proxying locally on the remote machine
        # Use a non-interactive curl to avoid hanging
        CURL_RESPONSE=\$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:80)
        
        if [ \"\$CURL_RESPONSE\" -eq 200 ] || [ \"\$CURL_RESPONSE\" -eq 302 ]; then
            echo 'Local (127.0.0.1:80) curl check passed. HTTP Status: '\$CURL_RESPONSE
        else
            echo 'Local (127.0.0.1:80) curl check failed. HTTP Status: '\$CURL_RESPONSE
            exit 1
        fi
    "

    log "INFO" "Executing remote status and local curl validation checks..."
    if ! ssh -i "$SSH_KEY_PATH" "$REMOTE_USER"@"$REMOTE_IP" "$remote_validation_commands" 2>&1 | tee -a "$LOG_PATH"; then
        error_exit "Deployment validation checks failed on the remote server." 19
    fi
    log "SUCCESS" "All remote checks passed (Docker, Container Status, Nginx Proxy via localhost:80)."
    
    log "SUCCESS" "--- DEPLOYMENT COMPLETE ---"
    log "SUCCESS" "Application should be accessible via HTTP on $REMOTE_IP (Port 80)."
    
    # Clean up local repository copy
    cleanup_local
    exit 0
}

# --- Main Execution ---
main() {
    log "INFO" "Starting deployment script execution..."
    
    get_parameters "$@"  # Collect all user inputs
    manage_repo          # Clone or pull the repository
    verify_deployment_files # Verify Dockerfile/docker-compose.yml and set DEPLOY_METHOD
    prepare_remote_environment # Test SSH and install Docker/Nginx remotely
    deploy_application   # Transfer files, build, and run the container
    configure_nginx      # Setup Nginx reverse proxy
    validate_deployment  # Final checks and cleanup
}

main "$@"