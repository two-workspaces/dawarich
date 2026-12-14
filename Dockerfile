# Dawarich from its official image (Ruby on Rails app with Sidekiq, assets precompiled).
# Bump the tag to upgrade: the migrations run on the next boot.
FROM freikin/dawarich:1.25.0

# Railway wrapper: checks, volume layout, first admin, notice page (see railway/entrypoint.sh).
# railway.rb is a Rails initializer: client IP from Railway's X-Real-IP, and no https
# redirect for the healthcheck path. railway.rake: first admin + seeds (railway/setup.rb).
COPY railway/ /usr/local/share/railway/
RUN chmod 0755 /usr/local/share/railway/entrypoint.sh \
 && bash -n /usr/local/share/railway/entrypoint.sh \
 && ruby -c /usr/local/share/railway/check-redis.rb \
 && ruby -c /usr/local/share/railway/setup.rb \
 && ruby -c /usr/local/share/railway/railway.rb \
 && node --check /usr/local/share/railway/notice.mjs \
 && ruby -c /usr/local/share/railway/railway.rake \
 && cp /usr/local/share/railway/railway.rb /var/app/config/initializers/zz_railway.rb \
 && cp /usr/local/share/railway/railway.rake /var/app/lib/tasks/railway.rake

# One process: Puma with Sidekiq embedded (upstream's default Compose shape since 1.x),
# so the app and its background jobs share one service and one volume.
ENV RAILS_ENV=production \
    SELF_HOSTED=true \
    SIDEKIQ_EMBEDDED=true \
    WEB_CONCURRENCY=0 \
    RAILS_LOG_TO_STDOUT=true

ENTRYPOINT ["/usr/local/share/railway/entrypoint.sh"]
CMD []
