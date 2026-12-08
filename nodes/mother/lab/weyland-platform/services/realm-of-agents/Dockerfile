FROM python:3.12.16-slim@sha256:5b5fe805d367f8f5a359ded6ab2652b7f9a206453ee6ee789c0045ba6ec15016

WORKDIR /app

# No torch / embedder — every agent reasons via LiteLLM (wl-* lanes) and reaches tools over MCP (Bifrost VK), so the pod
# stays light. langgraph + langchain-openai drive each ReAct loop; langchain-mcp-adapters loads the VK tool surface.
# Pinned 2026-10-08 (B202): requirements.txt is the exact package set of the live v21 image; requirements.in is the
# human-maintained source (see its header for how to regenerate). This used to `pip install` the list unpinned.
COPY requirements.txt /tmp/requirements.txt
RUN pip install --no-cache-dir -r /tmp/requirements.txt

COPY config.py budget.py roster.py roles.py obs.py prompts.py llm.py fleet.py agents.py realms.py router.py context_trials.py evalrun.py cards.py a2a.py stream.py console.html app.py /app/

RUN useradd -u 10001 -m appuser && chown -R appuser /app
USER appuser

EXPOSE 8080

# --no-access-log: kill the per-request access spam (k8s liveness/readiness/metrics probes hammer /health,/ready,/metrics
# every few seconds and bury the real trace). The [realm] step-logs are separate prints and survive.
# --proxy-headers + --forwarded-allow-ips=*: trust Traefik's X-Forwarded-Proto so request-derived card URLs come back
# https (not http) when reached through the realm.weyland.lab ingress. LAN-only → trust all forwarders.
CMD ["uvicorn", "app:app", "--host", "0.0.0.0", "--port", "8080", "--no-access-log", "--proxy-headers", "--forwarded-allow-ips=*"]
