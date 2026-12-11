FROM mcr.microsoft.com/dotnet/sdk:9.0 AS build
WORKDIR /src

COPY ["WeddingApp.Api/WeddingApp.Api.csproj", "WeddingApp.Api/"]
COPY ["WeddingApp.Shared/WeddingApp.Shared.csproj", "WeddingApp.Shared/"]
RUN dotnet restore "WeddingApp.Api/WeddingApp.Api.csproj"

COPY . .
WORKDIR "/src/WeddingApp.Api"
RUN dotnet publish "WeddingApp.Api.csproj" -c Release -o /app/publish /p:UseAppHost=false

FROM mcr.microsoft.com/dotnet/aspnet:9.0 AS final
WORKDIR /app
EXPOSE 8080
COPY --from=build /app/publish .
ENTRYPOINT ["dotnet", "WeddingApp.Api.dll"]