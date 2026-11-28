.PHONY: all test check-personal-data check-secrets ci

# Local: everything CI runs.
all: ci

test:
	npm test

# Real people's data never goes in this public repo.
check-personal-data:
	npm run --silent check:personal-data

# Scans the whole git history and the working tree for keys, tokens and
# passwords. Needs gitleaks (brew install gitleaks).
check-secrets:
	@command -v gitleaks >/dev/null || { echo "gitleaks not found: brew install gitleaks"; exit 1; }
	gitleaks git --redact --no-banner .
	gitleaks dir --redact --no-banner .

ci: test check-personal-data check-secrets
