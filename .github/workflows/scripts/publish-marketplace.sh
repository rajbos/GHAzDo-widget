#!/usr/bin/env bash
#
# Publish an Azure DevOps extension (.vsix) to the Marketplace using
# Marketplace Trusted Publishing (GitHub OIDC) instead of a PAT.
#
# Flow:
#   1. Request a GitHub Actions OIDC token for the audience marketplace.visualstudio.com.
#   2. Exchange it at the Marketplace token endpoint for a short-lived (~15 min)
#      publish credential, scoped to the publisher in the extension manifest.
#   3. Run tfx extension publish with that credential as the token.
#
# Requires: the job has `permissions: id-token: write`, and the publisher has a
# Trusted Publishing policy for this repository + the calling workflow file.
#
# Usage: publish-marketplace.sh <vsix-path> <publisher-name>

set -euo pipefail

VSIX="${1:?Usage: publish-marketplace.sh <vsix-path> <publisher-name>}"
PUBLISHER="${2:?Usage: publish-marketplace.sh <vsix-path> <publisher-name>}"

if [ ! -f "$VSIX" ]; then
  echo "::error::VSIX not found: $VSIX"
  exit 1
fi

if [ -z "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ] || [ -z "${ACTIONS_ID_TOKEN_REQUEST_TOKEN:-}" ]; then
  echo "::error::No GitHub OIDC token available. The publishing job needs 'permissions: id-token: write'."
  exit 1
fi

# 1. GitHub OIDC token for the Marketplace audience.
OIDC_URL="${ACTIONS_ID_TOKEN_REQUEST_URL}"
# Append audience parameter (preserving any existing query params).
if [[ "$OIDC_URL" == *\?* ]]; then
  OIDC_URL="${OIDC_URL}&audience=marketplace.visualstudio.com"
else
  OIDC_URL="${OIDC_URL}?audience=marketplace.visualstudio.com"
fi

OIDC_RESPONSE=$(curl -sf \
  -H "Authorization: Bearer ${ACTIONS_ID_TOKEN_REQUEST_TOKEN}" \
  -H "Accept: application/json" \
  "$OIDC_URL") || {
  echo "::error::Failed to request a GitHub OIDC token."
  exit 1
}

OIDC_TOKEN=$(echo "$OIDC_RESPONSE" | jq -r '.value // empty')
if [ -z "$OIDC_TOKEN" ]; then
  echo "::error::GitHub OIDC token request returned no token."
  exit 1
fi
echo "::add-mask::${OIDC_TOKEN}"

# 2. Exchange it for a short-lived Marketplace publish credential.
EXCHANGE_RESPONSE=$(curl -sf -X POST \
  "https://marketplace.visualstudio.com/_apis/gallery/token?api-version=7.2-preview.1" \
  -H "Authorization: FederatedToken ${OIDC_TOKEN}" \
  -H "Accept: application/json" \
  -H "X-Market-CI-Provider: github-actions" \
  -H "Content-Type: application/json" \
  -d "{\"publisherName\": \"${PUBLISHER}\"}") || {
  echo "::error::Marketplace OIDC token exchange failed for publisher '${PUBLISHER}'. Check its Trusted Publishing policy matches this repository and workflow file."
  exit 1
}

CREDENTIAL=$(echo "$EXCHANGE_RESPONSE" | jq -r '.credential // empty')
if [ -z "$CREDENTIAL" ]; then
  echo "::error::Marketplace OIDC token exchange returned no credential."
  exit 1
fi
echo "::add-mask::${CREDENTIAL}"
echo "Obtained Marketplace credential for publisher '${PUBLISHER}' via Trusted Publishing"

# 3. Publish with tfx-cli using the exchanged credential.
echo "Publishing ${VSIX} to Azure DevOps Marketplace..."
npx tfx extension publish \
  --vsix "$VSIX" \
  --service-url https://marketplace.visualstudio.com \
  --token "$CREDENTIAL"

echo "Published to Azure DevOps Marketplace"
