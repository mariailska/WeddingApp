using WeddingApp.Shared.Enums;

namespace WeddingApp.Shared.DTOs;

public record SubmitRsvpDto(string? Notes, List<RsvpGuestDto> Guests);

public record RsvpGuestDto(string Name, AttendanceStatus Attendance);