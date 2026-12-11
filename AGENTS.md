# Repository notes

- `WeddingApp.sln` contains three .NET 9 projects: `WeddingApp.Api` (ASP.NET Core API), `WeddingApp.Client` (Blazor WebAssembly), and `WeddingApp.Shared` (DTOs/enums shared by both). Build from the repository root with `dotnet build WeddingApp.sln`.
- There are currently no test projects or CI workflows in the repository.
- Current build baseline: `dotnet build WeddingApp.sln` fails because `WeddingApp.Api/Controllers/InvitationsController.cs` references the missing `SubmitRsvpDto`. It also reports a nullability warning in `WeddingApp.Api/Services/InvitationService.cs`.
- The API applies EF Core migrations at startup. Model changes belong in `WeddingApp.Api/Data/WeddingDbContext.cs`; migrations are under `WeddingApp.Api/Data/Migrations/`. The `dotnet-ef` tool manifest is `WeddingApp.Api/.config/dotnet-tools.json`; restore and run it from `WeddingApp.Api` before adding a migration (`dotnet tool restore`, then `dotnet ef migrations add <Name>`).
- Local API settings in `WeddingApp.Api/appsettings.json` are placeholders; the API needs a reachable PostgreSQL database and valid configuration. `compose.yaml` expects its referenced secrets/settings in a root `.env` file (ignored by Git).
- Local HTTPS ports do not currently agree: the client targets `https://localhost:7001` in development, but the API launch profile uses `https://localhost:7255` (or HTTP `5013`). API CORS allows the client HTTPS origin `https://localhost:7030`. Align the API URL and client base URL before running both locally.
- In Compose, the client’s Nginx proxies `/api/` to the `api` service on port `8080`; preserve that path when changing container networking or API routing.
