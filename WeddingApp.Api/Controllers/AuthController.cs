using Microsoft.AspNetCore.Mvc;
using WeddingApp.Api.Auth;

namespace WeddingApp.Api.Controllers;

[ApiController]
[Route("api/auth")]
public class AuthController(JwtTokenGenerator tokenGenerator, IConfiguration configuration) : ControllerBase
{
    public record LoginRequest(string Username, string Password);

    [HttpPost("login")]
    public IActionResult Login([FromBody] LoginRequest request)
    {
        var adminUser = configuration["AdminAuth:Username"];
        var adminPass = configuration["AdminAuth:Password"];

        if (request.Username != adminUser || request.Password != adminPass)
        {
            return Unauthorized("Invalid username or password.");
        }

        var token = tokenGenerator.GenerateToken(request.Username, role: "Admin");
        return Ok(new { token });
    }
}