# Golden path C#/.NET / ASP.NET Core (.NET 10). Multi-stage: sdk build → aspnet run. buildkit → registry.weyland.lab/golden-dotnet-aspnet.
# The app never references ../Backends, and the guard below fails the build if a backend client is ever published.
# smoke/ is the deep contract v2 smoke (.smoke), base library only.
FROM mcr.microsoft.com/dotnet/sdk:10.0.404@sha256:cf3f65c82e25016f002204a1940137934f5a368b4fa7084b6b744b08a4832eff AS build
WORKDIR /src
COPY App/App.csproj ./App/
COPY Smoke/Smoke.csproj ./Smoke/
RUN dotnet restore App/App.csproj && dotnet restore Smoke/Smoke.csproj
COPY App/*.cs ./App/
COPY Smoke/*.cs ./Smoke/
RUN dotnet publish App/App.csproj -c Release -o /app --no-restore \
 && dotnet publish Smoke/Smoke.csproj -c Release -o /app/smoke --no-restore \
 && ls /app > /tmp/published.txt \
 && grep -qx 'App.dll' /tmp/published.txt \
 && if grep -E '^(Npgsql|StackExchange\.Redis|Confluent\.Kafka|AWSSDK)' /tmp/published.txt; then echo 'a backend client is in the published app' >&2; exit 1; fi
FROM mcr.microsoft.com/dotnet/aspnet:10.0.15@sha256:446dbac5f41166b69462c29c109999b5bfc893993c4fe112cfe4a25e953272c5
WORKDIR /app
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin appuser
COPY --from=build /app ./
USER 10001
EXPOSE 8080
ENTRYPOINT ["dotnet", "App.dll"]
