/*
  SYNTHETIC test identities for the fake CATBERT. All names, IDs and emails are invented.
  Emails use the reserved example.edu domain; smtp4dev captures all mail anyway.

  Role names the app checks (Admin, User, RecruitmentManager, EmulationUser; RecruitmentWeb/Authorized/Web.config L16)
  are created below. Committee membership lives in the Recruitment DB and is seeded by 06-seed.sql; every
  synthetic login gets CATBERT Users/Login rows.

  Idempotent (insert-if-missing by natural key).
*/
SET NOCOUNT ON;

-- Units (departments). FIS codes chosen to match existing CSS themes in RecruitmentWeb/departmentstyles.css.
-- ADNO is mandatory: PositionDetails.aspx.cs L20 uses it as the default theme department.
DECLARE @units TABLE (FIS char(4), FullName nvarchar(100), ShortName nvarchar(50), PPS nvarchar(6), School nvarchar(2));
INSERT @units VALUES
 ('ADNO', N'Dean''s Office (Synthetic)',           N'Dean''s Office', N'000001', N'01'),
 ('CHEM', N'Department of Chemistry (Synthetic)',  N'Chemistry',      N'000002', N'02'),
 ('APLS', N'Department of Plant Sciences (Synthetic)', N'Plant Sciences', N'000003', N'01'),
 ('AANS', N'Department of Animal Science (Synthetic)', N'Animal Science', N'000004', N'01');
INSERT dbo.Unit (FullName, ShortName, PPS_Code, FIS_Code, SchoolCode)
SELECT u.FullName, u.ShortName, u.PPS, u.FIS, u.School FROM @units u
WHERE NOT EXISTS (SELECT 1 FROM dbo.Unit x WHERE x.FIS_Code = u.FIS);

-- People. login IDs are lower-case (CommitteeManagement.aspx.cs L207 lower-cases LoginIDs).
DECLARE @people TABLE (LoginID nvarchar(50), FirstName nvarchar(50), LastName nvarchar(50), Email nvarchar(100), EmployeeID nvarchar(9));
INSERT @people VALUES
 (N'admin01',  N'Avery',  N'Admin (Synthetic)',     N'admin01@example.edu',  N'900000001'),
 (N'rmchem',   N'Casey',  N'Chemmanager (Synthetic)', N'rmchem@example.edu', N'900000002'),
 (N'rmplant',  N'Jordan', N'Plantmanager (Synthetic)', N'rmplant@example.edu', N'900000003'),
 (N'staff01',  N'Taylor', N'Staff (Synthetic)',     N'staff01@example.edu',  N'900000004'),
 (N'chair01',  N'Morgan', N'Chair (Synthetic)',     N'chair01@example.edu',  N'900000005'),
 (N'comm01',   N'Riley',  N'Member (Synthetic)',    N'comm01@example.edu',   N'900000006'),
 (N'comm02',   N'Quinn',  N'Member (Synthetic)',    N'comm02@example.edu',   N'900000007'),
 (N'fac01',    N'Jamie',  N'Faculty (Synthetic)',   N'fac01@example.edu',    N'900000008'),
 (N'rev01',    N'Rowan',  N'Reviewer (Synthetic)',  N'rev01@example.edu',    N'900000009'),
 (N'norole01', N'Drew',   N'Noaccess (Synthetic)',  N'norole01@example.edu', N'900000010');

INSERT dbo.Users (FirstName, LastName, Email, EmployeeID, SID, Inactive)
SELECT p.FirstName, p.LastName, p.Email, p.EmployeeID, N'SYN-' + p.LoginID, 0 FROM @people p
WHERE NOT EXISTS (SELECT 1 FROM dbo.Login l WHERE l.LoginID = p.LoginID)
  AND NOT EXISTS (SELECT 1 FROM dbo.Users u WHERE u.SID = N'SYN-' + p.LoginID);

INSERT dbo.Login (LoginID, UserID)
SELECT p.LoginID, u.UserID FROM @people p JOIN dbo.Users u ON u.SID = N'SYN-' + p.LoginID
WHERE NOT EXISTS (SELECT 1 FROM dbo.Login l WHERE l.LoginID = p.LoginID);

-- Unit associations (CATBERT.dbo.UserUnit, read through vUserUnit).
DECLARE @uu TABLE (LoginID nvarchar(50), FIS char(4));
INSERT @uu VALUES (N'admin01','ADNO'), (N'staff01','ADNO'), (N'rmchem','CHEM'), (N'rmplant','APLS'), (N'rmplant','AANS'),
                  (N'chair01','CHEM'), (N'comm01','CHEM'), (N'comm02','APLS'), (N'fac01','CHEM'), (N'rev01','AANS');
INSERT dbo.UserUnit (UserID, UnitID)
SELECT l.UserID, un.UnitID FROM @uu x JOIN dbo.Login l ON l.LoginID = x.LoginID JOIN dbo.Unit un ON un.FIS_Code = x.FIS
WHERE NOT EXISTS (SELECT 1 FROM dbo.UserUnit e WHERE e.UserID = l.UserID AND e.UnitID = un.UnitID);

-- Application + roles. applicationName="Recruitment" in Web.config L97.
IF NOT EXISTS (SELECT 1 FROM dbo.Applications WHERE Name = N'Recruitment') INSERT dbo.Applications (Name) VALUES (N'Recruitment');
EXEC dbo.usp_insertRole N'Admin';
EXEC dbo.usp_insertRole N'User';
EXEC dbo.usp_insertRole N'RecruitmentManager';
EXEC dbo.usp_insertRole N'EmulationUser';
INSERT dbo.ApplicationRoles (ApplicationID, RoleID)
SELECT a.ApplicationID, r.RoleID FROM dbo.Applications a CROSS JOIN dbo.Roles r
WHERE a.Name = N'Recruitment' AND r.Role IN (N'Admin', N'User', N'RecruitmentManager', N'EmulationUser')
  AND NOT EXISTS (SELECT 1 FROM dbo.ApplicationRoles x WHERE x.ApplicationID = a.ApplicationID AND x.RoleID = r.RoleID);

EXEC dbo.usp_insertUserInRole N'admin01', N'Admin',              N'Recruitment', N'seed';
EXEC dbo.usp_insertUserInRole N'admin01', N'User',               N'Recruitment', N'seed';
EXEC dbo.usp_insertUserInRole N'admin01', N'EmulationUser',      N'Recruitment', N'seed';
EXEC dbo.usp_insertUserInRole N'rmchem',  N'RecruitmentManager', N'Recruitment', N'seed';
EXEC dbo.usp_insertUserInRole N'rmplant', N'RecruitmentManager', N'Recruitment', N'seed';
EXEC dbo.usp_insertUserInRole N'staff01', N'User',               N'Recruitment', N'seed';

-- Report
SELECT l.LoginID, u.FirstName + N' ' + u.LastName AS Name,
       ISNULL(STUFF((SELECT N', ' + r.Role FROM dbo.Permissions p JOIN dbo.Roles r ON r.RoleID = p.RoleID
                     WHERE p.UserID = u.UserID AND p.Inactive = 0 FOR XML PATH('')), 1, 2, N''), N'(none)') AS Roles,
       ISNULL(STUFF((SELECT N', ' + un.FIS_Code FROM dbo.UserUnit uu JOIN dbo.Unit un ON un.UnitID = uu.UnitID
                     WHERE uu.UserID = u.UserID FOR XML PATH('')), 1, 2, N''), N'') AS Units
FROM dbo.Login l JOIN dbo.Users u ON u.UserID = l.UserID
ORDER BY l.LoginID;
