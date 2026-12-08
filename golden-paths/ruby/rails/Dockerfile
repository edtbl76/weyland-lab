# Golden path Ruby / Rails (Puma). Multi-stage: build gems → slim run. buildkit → registry.weyland.lab/golden-ruby-rails.
# The client gems sit in the Gemfile's optional `integration` group, which `bundle install` skips; the guard below
# fails the build if one is ever installed. smoke/ is the deep contract v2 smoke (.smoke), the standard library only.
FROM ruby:3.3.14-slim@sha256:cda9dadf8f3f78c2e0021dc2932170ddf461ff1269ab96e0f931320a315c7b7c AS build
WORKDIR /app
RUN apt-get update && apt-get install -y --no-install-recommends build-essential && rm -rf /var/lib/apt/lists/*
COPY Gemfile Gemfile.lock ./
RUN bundle config set --local without "development test" && bundle config set --local frozen true \
    && bundle install --jobs 4 \
    && ls /usr/local/bundle/gems > /tmp/gems.txt \
    && grep -q '^puma-' /tmp/gems.txt \
    && if grep -E '^(pg|redis|rdkafka|aws-sdk-s3)-[0-9]' /tmp/gems.txt; then echo 'a backend client gem is installed' >&2; exit 1; fi

FROM ruby:3.3.14-slim@sha256:cda9dadf8f3f78c2e0021dc2932170ddf461ff1269ab96e0f931320a315c7b7c
WORKDIR /app
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin appuser
COPY --from=build /usr/local/bundle /usr/local/bundle
COPY --from=build /app/Gemfile.lock ./
COPY Gemfile ./
COPY config ./config
COPY lib ./lib
COPY smoke ./smoke
COPY app ./app
COPY config.ru ./
USER 10001
EXPOSE 8080
CMD ["bundle", "exec", "puma", "-C", "config/puma.rb", "config.ru"]
