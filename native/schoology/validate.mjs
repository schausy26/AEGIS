export function validateAssignments(items) {
  if (!Array.isArray(items) || items.length > 500)
    throw Error("Invalid assignment list");

  return items.map(item => {
    if (!item || typeof item !== "object")
      throw Error("Invalid assignment");

    for (const key of ["title", "course", "deadline"]) {
      if (typeof item[key] !== "string" ||
          item[key].length > 500 ||
          /[\x00-\x1f\x7f]/.test(item[key]))
        throw Error("Invalid field");
    }

    if (!item.title.trim() || !item.course.trim())
      throw Error("Missing assignment information");

    if (!["upcoming", "overdue"].includes(item.status))
      throw Error("Invalid status");

    if (item.url !== null && (typeof item.url !== "string" ||
        !/^https:\/\/example\.schoology\.com\/assignment\/\d+\/?$/.test(item.url)))
      throw Error("Invalid URL");

    return {
      title: item.title,
      course: item.course,
      deadline: item.deadline,
      url: item.url,
      status: item.status
    };
  });
}
