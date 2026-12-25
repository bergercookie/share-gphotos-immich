root := source_directory() / '..'

# All security checks. Needs gitleaks, osv-scanner and zizmor
check: secrets vulnerabilities workflows

# Look for passwords and keys in the whole history
secrets:
    gitleaks git --redact '{{ root }}'

# Look up the app's packages in the OSV database
vulnerabilities:
    osv-scanner scan source --lockfile '{{ root }}/app/pubspec.lock'

# Look for unsafe patterns in the GitHub workflows
workflows:
    zizmor --min-severity medium '{{ root }}/.github'
