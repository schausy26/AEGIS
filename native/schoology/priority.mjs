export function prioritize(items) {
  const now = Date.now();

  return items.map(item => {
    const date = Date.parse(
      item.deadline.replace(/^Due /, "").replace(" at ", " ")
    );

    const hours = (date - now) / 3600000;

    let priority = "LATER";
    let rank = 5;

    if (item.status === "overdue" || hours < 0) {
      priority = "OVERDUE — CHECK STATUS";
      rank = 3;
    } else if (!Number.isFinite(hours)) {
      priority = "CHECK DEADLINE";
      rank = 4;
    } else if (hours <= 3) {
      priority = "URGENT";
      rank = 1;
    } else if (hours <= 24) {
      priority = "HIGH";
      rank = 2;
    }

    return {...item, priority, rank, date};
  }).sort((a,b) => a.rank - b.rank || a.date - b.date);
}
