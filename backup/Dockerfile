FROM postgres:19.0-trixie
RUN apt-get update \
 && apt-get install -y --no-install-recommends cron awscli ca-certificates tzdata \
 && rm -rf /var/lib/apt/lists/*
COPY backup.sh entrypoint.sh /usr/local/bin/
RUN chmod +x /usr/local/bin/backup.sh /usr/local/bin/entrypoint.sh
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
