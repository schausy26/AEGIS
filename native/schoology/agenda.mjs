export function validateAgenda(agenda) {
  if (!agenda || typeof agenda.courseID !== "string" ||
      !/^\d{1,20}$/.test(agenda.courseID))
    throw Error("Invalid course ID");

  if (!Number.isSafeInteger(agenda.scannedAt) ||
      agenda.scannedAt <= 0 ||
      agenda.scannedAt > Date.now() + 5000)
    throw Error("Invalid timestamp");

  if (!Array.isArray(agenda.entries) ||
      agenda.entries.length > 100)
    throw Error("Invalid agenda");

  const entries = agenda.entries.map(entry => {
    const types = [
      "DEADLINE", "CLASS ACTIVITY",
      "NO SCHOOL", "ASSESSMENT"
    ];

    if (!types.includes(entry.type))
      throw Error("Invalid classification");

    if (!/^(MONDAY|TUESDAY|WEDNESDAY|THURSDAY|FRIDAY|SATURDAY|SUNDAY)$/i.test(entry.day))
      throw Error("Invalid day");

    if (typeof entry.description !== "string" ||
        entry.description.length > 2000 ||
        /[\x00-\x1f\x7f]/.test(entry.description))
      throw Error("Invalid description");

    return {
      day: entry.day.toUpperCase(),
      type: entry.type,
      description: entry.description
    };
  });

  return {
    courseID: agenda.courseID,
    scannedAt: agenda.scannedAt,
    entries
  };
}
