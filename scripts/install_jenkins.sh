#!/usr/bin/env bash
set -euo pipefail

# -----------------------------------------------------------------------------
# Jenkins Provisioning Script
# - Installs Java & Jenkins
# - Creates Groovy init scripts to:
#   1. Install all plugins defined in settings.yaml
#   2. Create the admin user/password defined in settings.yaml
# -----------------------------------------------------------------------------

JENKINS_ADMIN_USER="${JENKINS_ADMIN_USER:-admin}"
JENKINS_ADMIN_PASSWORD="${JENKINS_ADMIN_PASSWORD:-vagrant}"
JENKINS_PLUGINS="${JENKINS_PLUGINS:-}"

echo "--- Jenkins provisioning started ---"

# 1. Install Dependencies
echo "Installing dependencies..."
export DEBIAN_FRONTEND=noninteractive
mkdir -p /etc/apt/keyrings
apt-get update -y -q
apt-get install -y -q fontconfig openjdk-21-jre wget gnupg curl

# 2. Configure Jenkins Repository
KEY_PATH="/etc/apt/keyrings/jenkins-keyring.asc"
if [ ! -f "$KEY_PATH" ]; then
  wget -O "$KEY_PATH" https://pkg.jenkins.io/debian-stable/jenkins.io-2023.key
fi

JENKINS_LIST="/etc/apt/sources.list.d/jenkins.list"
REPO_LINE="deb [signed-by=${KEY_PATH}] https://pkg.jenkins.io/debian-stable binary/"
if [ ! -f "$JENKINS_LIST" ] || ! grep -Fxq "$REPO_LINE" "$JENKINS_LIST" 2>/dev/null; then
  echo "$REPO_LINE" | tee "$JENKINS_LIST" > /dev/null
fi

# 3. Install Jenkins
apt-get update -y -q
if ! dpkg -s jenkins >/dev/null 2>&1; then
  echo "Installing Jenkins package..."
  apt-get install -y -q jenkins
else
  echo "Jenkins already installed."
fi

# 4. Setup Init Scripts (Groovy)
GROOVY_DIR="/var/lib/jenkins/init.groovy.d"
mkdir -p "$GROOVY_DIR"

# --- Script 1: Plugin Installer ---
if [ -n "$JENKINS_PLUGINS" ]; then
  echo "Creating 01-install-plugins.groovy..."
  cat > "$GROOVY_DIR/01-install-plugins.groovy" <<EOF
import jenkins.model.*
import java.util.logging.Logger

def logger = Logger.getLogger("")
def installed = false
def pluginParameter = "${JENKINS_PLUGINS}"
def plugins = pluginParameter.split(',').collect { it.trim() }.findAll { it }
def instance = Jenkins.getInstance()
def pm = instance.getPluginManager()
def uc = instance.getUpdateCenter()

plugins.each { name ->
  if (!pm.getPlugin(name)) {
    logger.info("Installing plugin: " + name)
    def plugin = uc.getPlugin(name)
    if (plugin) {
      plugin.deploy()
      installed = true
    }
  }
}
if (installed) {
  logger.info("Plugins installed, saving state.")
  instance.save()
  // We do not restart here; we let the service restart handle it
}
EOF
fi

# --- Script 2: Security & Admin User ---
echo "Creating 02-configure-security.groovy..."
# Note: We inject the user/pass directly into the groovy script
cat > "$GROOVY_DIR/02-configure-security.groovy" <<EOF
import jenkins.model.*
import hudson.security.*
import java.util.logging.Logger

def logger = Logger.getLogger("")
def instance = Jenkins.getInstance()

def user = "${JENKINS_ADMIN_USER}"
def pass = "${JENKINS_ADMIN_PASSWORD}"

logger.info("Configuring security realm...")

// 1. Set up HudsonPrivateSecurityRealm (Internal User Database)
def hudsonRealm = new HudsonPrivateSecurityRealm(false)
hudsonRealm.createAccount(user, pass)
instance.setSecurityRealm(hudsonRealm)

// 2. Set up Authorization (Full Control for Logged In Users is standard for labs)
// Alternatively use MatrixAuthorizationStrategy if matrix-auth plugin is installed
def strategy = new FullControlOnceLoggedInAuthorizationStrategy()
instance.setAuthorizationStrategy(strategy)

instance.save()
logger.info("Admin user '" + user + "' created and security configured.")
EOF

# Ensure permissions
chown -R jenkins:jenkins "$GROOVY_DIR"
chmod -R 0755 "$GROOVY_DIR"

# 5. Restart Jenkins to apply Groovy scripts
echo "Restarting Jenkins to run init scripts..."
systemctl enable jenkins
systemctl restart jenkins

# 6. Wait for Jenkins
echo "Waiting for Jenkins to become available..."
for i in {1..60}; do
  if curl -sSf "http://127.0.0.1:8080/login" >/dev/null 2>&1; then
    echo "Jenkins is up!"
    break
  fi
  sleep 3
done

# 7. Write Final Info
mkdir -p /vagrant
cat > /vagrant/jenkins-firstboot.txt <<EOF
Jenkins Provisioning Complete.
------------------------------
URL: http://localhost:8080
Admin User: ${JENKINS_ADMIN_USER}
Admin Pass: ${JENKINS_ADMIN_PASSWORD}

Plugins Installed:
${JENKINS_PLUGINS}
EOF

chown vagrant:vagrant /vagrant/jenkins-firstboot.txt || true
echo "--- Jenkins provisioning finished ---"