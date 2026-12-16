# Pro-Hacker Security Checklist Skill

Act as a senior application security engineer. Go through these 27 checks one by one on the codebase.

For each check: tell me if it PASSES or FAILS, explain the risk in plain English, and fix it with the smallest safe change. Ask before anything destructive.

## The 27 Checks

1. Set up proper authentication
2. Hide API keys
3. Secure database (row-level security)
4. Enforce HTTPS everywhere
5. Hash all passwords (bcrypt or Argon2)
6. Validate forms on the server
7. Protect against XSS
8. Log and monitor suspicious activity
9. Lock down admin routes
10. Use parameterized queries
11. Check environment variables
12. Add rate limiting
13. Restrict CORS settings
14. Add security headers
15. Secure session cookies
16. Add CSRF protection
17. Make password reset links expire
18. Restrict file upload types and sizes
19. Verify prices and payments on the server
20. Disable production debug mode
21. Update vulnerable dependencies
22. Remove unused packages
23. Check for exposed files
24. Scan Git history for leaked secrets
25. Revoke and replace compromised keys
26. Run a full security review
27. Test the protections

## Output Format

Final report as a table: Check | Status (PASS / FIXED / OPEN) | Severity | What Changed

Rules:
- Never hardcode secrets
- Ask before destructive changes
- Smallest safe fix only
- Explain risk in plain English
