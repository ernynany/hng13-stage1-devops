# hng13-stage1-devops

## Automated Bash Deployment Script (deploy.sh)



This script is a single, self-contained, POSIX-compliant Bash utility designed to automate the entire continuous deployment process for a Dockerized application to a remote Linux server.

It handles repository management, remote host preparation (installing Docker, Docker Compose, and Nginx), application deployment, Nginx reverse proxy configuration, and validation.


## Features
- **Parameter Collection:** Securely prompts for Git credentials, SSH details, and deployment options.
- **Git Integration: Clones the repository using a Personal Access Token (PAT**) or pulls existing changes, then checks out the specified branch
- **Remote Setup:** Installs docker, docker-compose, and nginx on the remote server if they are missing.
- **Deployment:** Uses rsync for efficient file transfer and either raw docker or docker-compose to build and run the application container(s).
- **Reverse Proxy:** Configures Nginx to forward port 80 traffic to the application's internal container port.
- **Error Handling:** Implements robust logging, trap functions for unexpected errors, and meaningful exit codes.
- **Idempotency & Cleanup:** Designed to be safely re-run without breaking existing setups. Includes a ``--cleanup`` flag to remove all deployed resources.


## Prerequisites

- Local Machine: You must have git, ssh, and rsync installed.

- **Git:** You need a Personal Access Token (PAT) with repo scope for private repository access.

- **Remote Server:** Must be a Linux distribution (script uses apt commands, assuming Debian/Ubuntu).


## Usage

1. **Make the script executable**

    ``chmod +x deploy.sh``


2. **Run the deployment**

    ntering all necessary parameters (Git URL, PAT, SSH credentials, and port).

    ``./deploy.sh``


**Example Prompts:**

```
Git Repository URL (...): [https://github.com/myuser/my-app.git](https://github.com/myuser/my-app.git)
Personal Access Token (PAT): ****************************************
Branch name to deploy (default: main): staging
Remote SSH Username: deploy_user
Remote Server IP/Hostname: 192.168.1.100
Path to SSH Private Key (e.g., ~/.ssh/id_rsa): ~/.ssh/id_rsa_deploy
Application Internal Container Port (e.g., 8080): 8080
```



3. **Cleanup Deployed Resources**

    To stop containers, remove the project directory, and remove the Nginx configuration on the remote server, run the script with the --cleanup flag.

    You will still be prompted for your SSH details to authorize the remote action.

    ``./deploy.sh --cleanup``


**Logging**

All script actions, including success messages, warnings, and errors, are logged to a timestamped file in the current working directory, for example: ``deploy_20251022_103045.log.``