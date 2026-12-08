using Microsoft.AspNetCore.Mvc;
using WeddingApp.Api.Services;
using WeddingApp.Shared.DTOs;
using WeddingApp.Shared.Enums;

namespace WeddingApp.Api.Controllers;

[ApiController]
[Route("api/z")]
public class InvitationController : ControllerBase
{
    private readonly ILogger<InvitationController> _logger;
    private readonly IInvitationService _invitationService;

    public InvitationController(ILogger<InvitationController> logger, IInvitationService invitationService)
    {
        _logger = logger;
        _invitationService = invitationService;
    }
    
    [HttpGet ("{token}")]
    public async Task<ActionResult<InvitationDto>> GetInvitation(string token)
    {
        var invitation = await _invitationService.GetByTokenAsync(token);

        if (invitation == null)
        {
            _logger.LogInformation($"Invitation with Token {token} not found");
            return NotFound();
        }

        return Ok(invitation);
    }
    
    [HttpPut("{token}/rsvp")]
    public async Task<IActionResult> SubmitRsvp(string token, [FromBody] SubmitRsvpDto dto)
    {
        var existing = await _invitationService.GetByTokenAsync(token);
        if (existing == null)
        {
            _logger.LogWarning("Attempted RSVP update for non-existent token: {Token}", token);
            return NotFound();
        }

        var existingGuests = existing.Guests.ToList();

        var safeUpdate = new UpdateInvitationDto
        {
            DisplayName = existing.DisplayName,
            AccommodationDetails = existing.AccommodationDetails,
            Notes = dto.Notes,
            Guests = dto.Guests.Select((g, i) => new UpdateGuestDto
            {
                Name = g.Name,
                Attendance = g.Attendance,
                Diet = i < existingGuests.Count ? existingGuests[i].Diet : DietaryRequirement.Normal
            }).ToList()
        };
        

        var updated = await _invitationService.UpdateAsync(token, safeUpdate);
        return Ok(updated);
    }
}