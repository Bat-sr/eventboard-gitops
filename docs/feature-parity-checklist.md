# Feature parity checklist

Goal: everything in EventBoard works the same as before the split. Run this on `docker compose` first (see GETTING-STARTED.md), then repeat a short part on kind (dev).

Use two browsers (or one normal and one private window) for user A and user B. Tick each box.

## The 18 checks

- [ ] 1. The board loads without login. Search and every filter work.
- [ ] 2. Register user A (you are logged in at once). Log out. Log in again with "Remember me".
- [ ] 3. Register user B.
- [ ] 4. A creates a FIFO post and an owner-selects post. The manage page shows each of them (it shows one post at a time: the newest, or `/ActivityPost/Index/<id>`).
- [ ] 5. B joins the FIFO post. B is accepted at once.
- [ ] 6. A's bell shows "New Member Joined". B's bell shows "Application Accepted".
- [ ] 7. Fill the FIFO post (create it with a small "max members" so that the joining users fill it). The post becomes Closed. A and the members who joined earlier get "Activity is Now Full" (the member who filled the post gets "Application Accepted", same as the original app).
- [ ] 8. B applies to the owner-selects post. A accepts it (or rejects it). B gets a notification.
- [ ] 9. Close a post, delete it (hard delete), see it in Archive, restore it. Restore is blocked when the post is expired or full. Hard delete removes it for good.
- [ ] 10. A invites B from B's profile. B's My Board shows the invitation with A's name and a link to A's profile. B accepts. An application is created and A gets a notification.
- [ ] 11. The calendar shows posts and applications in the right month.
- [ ] 12. The profile shows history, upcoming activities, and the organized and joined counts.
- [ ] 13. Edit the profile (tags, interests, avatar URL). The change is saved.
- [ ] 14. The People page lists users. Search finds a user.
- [ ] 15. After the activity date: write a review for a post and a direct review on a profile, then update the direct review. An anonymous review shows "Anonymous User". The average rating updates.
- [ ] 16. A post whose deadline has passed becomes Expired within about 30 seconds.
- [ ] 17. "Mark read" and "Mark all read" work in the bell.
- [ ] 18. `/version` answers on all four services (web: `/version`; APIs: port 5101, 5102, 5103 in compose).

## Every action, and the service that now does it

This table is for the interview: "where did this controller action go?"

| # | Original action | Web route (unchanged) | Backend service | Check |
|---|---|---|---|---|
| 1 | Login page | GET /Login/Index | web | 2 |
| 2 | Login | POST /Login/Index | user-service | 2 |
| 3 | Register page | GET /Login/Register | web | 3 |
| 4 | Register | POST /Login/Register | user-service | 3 |
| 5 | Logout | POST /Login/Logout | web | 2 |
| 6 | Board | GET /Home/Index | event-service | 1 |
| 7 | Board search | GET /Home/Search | event-service | 1 |
| 8 | Privacy | GET /Home/Privacy | web | - |
| 9 | Error page | GET /Home/Error | web | - |
| 10 | Manage posts | GET /ActivityPost/Index | event-service + user-service | 4 |
| 11 | Archive | GET /ActivityPost/Archive | event-service | 9 |
| 12 | Close post | POST /ActivityPost/ClosePost | event-service | 9 |
| 13 | Restore post | POST /ActivityPost/RestorePost | event-service | 9 |
| 14 | Hard delete | POST /ActivityPost/HardDeletePost | event-service | 9 |
| 15 | Accept application | POST /ActivityPost/AcceptApplication | event-service | 8 |
| 16 | Reject application | POST /ActivityPost/RejectApplication | event-service | 8 |
| 17 | Apply | POST /ActivityPost/Apply | event-service | 8 |
| 18 | Create page | GET /ActivityPost/Create | web | 4 |
| 19 | Create post | POST /ActivityPost/Create | event-service | 4 |
| 20 | Calendar | GET /Calendar/Index | event-service | 11 |
| 21 | Join page | GET /Event/Join/{id} | event-service + user-service | 5 |
| 22 | Submit application | POST /Event/SubmitApplication | event-service | 5, 7 |
| 23 | Send invitation | POST /Invitation/Send | event-service (+ user-service) | 10 |
| 24 | Respond to invitation | POST /Invitation/Respond | event-service (+ user-service) | 10 |
| 25 | My Board | GET /MyBoard/Index | event-service + user-service | 10 |
| 26 | Unread notifications | GET /Notification/GetUnread | engagement-service | 6 |
| 27 | Mark read | POST /Notification/MarkRead | engagement-service | 17 |
| 28 | Mark all read | POST /Notification/MarkAllRead | engagement-service | 17 |
| 29 | People | GET /People/Index | user-service | 14 |
| 30 | People search | GET /People/Search | user-service | 14 |
| 31 | Profile | GET /Profile/Index | user + event + engagement | 12 |
| 32 | Update profile | POST /Profile/UpdateProfile | user-service | 13 |
| 33 | Review page | GET /Review/Create | user-service | 15 |
| 34 | Submit review | POST /Review/Submit | engagement-service | 15 |
| 35 | Update review | POST /Review/Update | engagement-service | 15 |
| 36 | Expiry background job | (timer) | engagement-service calls event-service | 16 |
| 37 | Health, version, migrate | /healthz/*, /version | every service | 18 |

## Known differences (on purpose)

- The profile update now changes only the logged-in user's own profile. The old app trusted a user id in the form (a security hole). A form with a foreign id now returns "not found".
- A notification can appear up to about 2 seconds later than before (the outbox worker runs every 2 seconds).
- If one service is down, only the pages that need it show a 503 page (or a JSON error). The rest keeps working.
- Quirks of the old app were kept on purpose (for example, the Archive list shows posts without their applications).
