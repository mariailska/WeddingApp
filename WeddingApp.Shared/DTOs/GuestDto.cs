using WeddingApp.Shared.Enums;

namespace WeddingApp.Shared.DTO_s;

public class GuestDto
{
    public int? InvitationId { get; set; }
    public string? Name { get; set; }
    public AttendanceStatus Attendance { get; set; } =
        AttendanceStatus.Undetermined;
    public DietaryRequirement Diet { get; set; } = DietaryRequirement.Normal;
}