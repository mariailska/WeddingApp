FROM mcr.microsoft.com/dotnet/sdk:9.0 AS build
WORKDIR /src

COPY ["WeddingApp.Client/WeddingApp.Client.csproj", "WeddingApp.Client/"]
COPY ["WeddingApp.Shared/WeddingApp.Shared.csproj", "WeddingApp.Shared/"]
RUN dotnet restore "WeddingApp.Client/WeddingApp.Client.csproj"

COPY . .
WORKDIR "/src/WeddingApp.Client"
RUN dotnet publish "WeddingApp.Client.csproj" -c Release -o /app/publish

FROM nginx:alpine AS final
COPY --from=build /app/publish/wwwroot /usr/share/nginx/html
COPY WeddingApp.Client/nginx.conf /etc/nginx/nginx.conf
EXPOSE 80