/*
  Fake CATBERT schema (local dev only). Idempotent.

  CATBERT is UC Davis CAES's central user/role database. Its real schema is not in the repo, so this
  file recreates ONLY the objects the Recruitments app touches, with the column names the app's SQL uses:

  Read via cross-database views/procs in the Recruitment DB (Recruitment.Sql/Create Scripts/CreateScheema.sql):
    CATBERT.dbo.Users     <- view vUsers   (L577-580)  + Email (mapped in Recruitment.Core/Domain/User.hbm.xml L12)
    CATBERT.dbo.Login     <- view vLogin   (L819-822), procs usp_InsertAccount (L1124), usp_InsertPosition, usp_UpdatePosition
    CATBERT.dbo.Unit      <- view vUnit    (L698-701), vUserUnit (L434-438), usp_getDepartments (L340-347)
    CATBERT.dbo.UserUnit  <- view vUserUnit (L434-438)

  Called directly over the "CATBERT" connection string by Recruitment.Providers/CAESDORoleProvider.cs
  (through CAESOps.dll DataOps -> Enterprise Library DatabaseFactory.CreateDatabase("CATBERT")):
    usp_getRolesInAppByLoginID(@AppName, @LoginID)          -> column Role     (IsUserInRole, GetRolesForUser)
    usp_getAllRolesInApp(@AppName)                           -> column Role     (GetAllRoles, RoleExists, RemoveUsersFromRoles)
    usp_getUsersInRole(@AppName, @RoleName)                  -> column LoginID  (GetUsersInRole)
    usp_getAllRoles                                          -> column Role     (AddUsersToRoles)
    usp_insertUserInRole(@LoginID, @RoleName, @AppName, @AddedBy)
    usp_deleteUserFromGroup(@LoginID, @RoleName, @AppName, @DeletedBy)
    usp_insertRole(@RoleName)
    usp_deleteEmptyRole(@RoleName)                           -> column LoginID
  The Applications/Roles/Permissions tables below are an INVENTED minimal backing store for those procs;
  only the proc names, parameter names and result column names are dictated by the app.

  Not created: usp_GetProfileProperties / usp_SetProfileProperties (profile provider is enabled="false"
  in RecruitmentWeb/Web.config L110), and the CATBERT web service / CatbertUserService iframe.
*/
SET NOCOUNT ON;
GO
IF OBJECT_ID(N'dbo.Users', N'U') IS NULL
CREATE TABLE dbo.Users (
    UserID      int IDENTITY(1,1) NOT NULL CONSTRAINT PK_Users PRIMARY KEY,
    FirstName   nvarchar(50)  NOT NULL,
    LastName    nvarchar(50)  NOT NULL,
    Email       nvarchar(100) NULL,
    Phone       nvarchar(20)  NULL,
    EmployeeID  nvarchar(9)   NULL,
    StudentID   nvarchar(9)   NULL,
    UserImage   varbinary(max) NULL,
    SID         nvarchar(50)  NULL,
    Inactive    bit NOT NULL CONSTRAINT DF_Users_Inactive DEFAULT (0),
    UserKey     uniqueidentifier NOT NULL CONSTRAINT DF_Users_UserKey DEFAULT (NEWID())
);
GO
IF OBJECT_ID(N'dbo.Login', N'U') IS NULL
CREATE TABLE dbo.Login (
    LoginID nvarchar(50) NOT NULL CONSTRAINT PK_Login PRIMARY KEY,
    UserID  int NOT NULL CONSTRAINT FK_Login_Users REFERENCES dbo.Users(UserID)
);
GO
IF OBJECT_ID(N'dbo.Unit', N'U') IS NULL
CREATE TABLE dbo.Unit (
    UnitID     int IDENTITY(1,1) NOT NULL CONSTRAINT PK_Unit PRIMARY KEY,
    FullName   nvarchar(100) NOT NULL,
    ShortName  nvarchar(50)  NULL,
    PPS_Code   nvarchar(6)   NULL,
    FIS_Code   char(4)       NOT NULL CONSTRAINT UQ_Unit_FIS UNIQUE,
    SchoolCode nvarchar(2)   NULL
);
GO
IF OBJECT_ID(N'dbo.UserUnit', N'U') IS NULL
CREATE TABLE dbo.UserUnit (
    UserUnitID int IDENTITY(1,1) NOT NULL CONSTRAINT PK_UserUnit PRIMARY KEY,
    UserID     int NOT NULL CONSTRAINT FK_UserUnit_Users REFERENCES dbo.Users(UserID),
    UnitID     int NOT NULL CONSTRAINT FK_UserUnit_Unit  REFERENCES dbo.Unit(UnitID),
    CONSTRAINT UQ_UserUnit UNIQUE (UserID, UnitID)
);
GO
-- ---- invented role store -------------------------------------------------------------
IF OBJECT_ID(N'dbo.Applications', N'U') IS NULL
CREATE TABLE dbo.Applications (
    ApplicationID int IDENTITY(1,1) NOT NULL CONSTRAINT PK_Applications PRIMARY KEY,
    Name          nvarchar(50) NOT NULL CONSTRAINT UQ_Applications_Name UNIQUE
);
GO
IF OBJECT_ID(N'dbo.Roles', N'U') IS NULL
CREATE TABLE dbo.Roles (
    RoleID int IDENTITY(1,1) NOT NULL CONSTRAINT PK_Roles PRIMARY KEY,
    Role   nvarchar(50) NOT NULL CONSTRAINT UQ_Roles_Role UNIQUE
);
GO
IF OBJECT_ID(N'dbo.ApplicationRoles', N'U') IS NULL
CREATE TABLE dbo.ApplicationRoles (
    ApplicationID int NOT NULL CONSTRAINT FK_AppRoles_App  REFERENCES dbo.Applications(ApplicationID),
    RoleID        int NOT NULL CONSTRAINT FK_AppRoles_Role REFERENCES dbo.Roles(RoleID),
    CONSTRAINT PK_ApplicationRoles PRIMARY KEY (ApplicationID, RoleID)
);
GO
IF OBJECT_ID(N'dbo.Permissions', N'U') IS NULL
CREATE TABLE dbo.Permissions (
    PermissionID  int IDENTITY(1,1) NOT NULL CONSTRAINT PK_Permissions PRIMARY KEY,
    UserID        int NOT NULL CONSTRAINT FK_Perm_Users REFERENCES dbo.Users(UserID),
    ApplicationID int NOT NULL CONSTRAINT FK_Perm_App   REFERENCES dbo.Applications(ApplicationID),
    RoleID        int NOT NULL CONSTRAINT FK_Perm_Role  REFERENCES dbo.Roles(RoleID),
    Inactive      bit NOT NULL CONSTRAINT DF_Perm_Inactive DEFAULT (0),
    AddedBy       nvarchar(50) NULL,
    AddedDate     datetime NOT NULL CONSTRAINT DF_Perm_AddedDate DEFAULT (GETDATE()),
    CONSTRAINT UQ_Permissions UNIQUE (UserID, ApplicationID, RoleID)
);
GO
-- ---- role-provider procs (names/params/columns dictated by CAESDORoleProvider.cs) --------
CREATE OR ALTER PROCEDURE dbo.usp_getRolesInAppByLoginID
    @AppName nvarchar(50),
    @LoginID nvarchar(50)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT DISTINCT r.Role
    FROM dbo.Permissions p
    JOIN dbo.Login l        ON l.UserID = p.UserID
    JOIN dbo.Users u        ON u.UserID = p.UserID
    JOIN dbo.Applications a ON a.ApplicationID = p.ApplicationID
    JOIN dbo.Roles r        ON r.RoleID = p.RoleID
    WHERE a.Name = @AppName AND l.LoginID = @LoginID AND p.Inactive = 0 AND u.Inactive = 0;
END
GO
CREATE OR ALTER PROCEDURE dbo.usp_getAllRolesInApp
    @AppName nvarchar(50)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT r.Role
    FROM dbo.ApplicationRoles ar
    JOIN dbo.Applications a ON a.ApplicationID = ar.ApplicationID
    JOIN dbo.Roles r        ON r.RoleID = ar.RoleID
    WHERE a.Name = @AppName
    ORDER BY r.Role;
END
GO
CREATE OR ALTER PROCEDURE dbo.usp_getUsersInRole
    @AppName  nvarchar(50),
    @RoleName nvarchar(50)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT DISTINCT l.LoginID
    FROM dbo.Permissions p
    JOIN dbo.Login l        ON l.UserID = p.UserID
    JOIN dbo.Applications a ON a.ApplicationID = p.ApplicationID
    JOIN dbo.Roles r        ON r.RoleID = p.RoleID
    WHERE a.Name = @AppName AND r.Role = @RoleName AND p.Inactive = 0;
END
GO
CREATE OR ALTER PROCEDURE dbo.usp_getAllRoles
AS
BEGIN
    SET NOCOUNT ON;
    SELECT Role FROM dbo.Roles ORDER BY Role;
END
GO
CREATE OR ALTER PROCEDURE dbo.usp_insertRole
    @RoleName nvarchar(50)
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.Roles WHERE Role = @RoleName)
        INSERT dbo.Roles (Role) VALUES (@RoleName);
END
GO
CREATE OR ALTER PROCEDURE dbo.usp_deleteEmptyRole
    @RoleName nvarchar(50)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @RoleID int = (SELECT RoleID FROM dbo.Roles WHERE Role = @RoleName);
    IF @RoleID IS NULL RETURN;
    IF NOT EXISTS (SELECT 1 FROM dbo.Permissions WHERE RoleID = @RoleID AND Inactive = 0)
    BEGIN
        DELETE dbo.Permissions      WHERE RoleID = @RoleID;
        DELETE dbo.ApplicationRoles WHERE RoleID = @RoleID;
        DELETE dbo.Roles            WHERE RoleID = @RoleID;
    END
    -- provider treats an empty result as "deleted"
    SELECT l.LoginID
    FROM dbo.Permissions p JOIN dbo.Login l ON l.UserID = p.UserID
    WHERE p.RoleID = @RoleID AND p.Inactive = 0;
END
GO
CREATE OR ALTER PROCEDURE dbo.usp_insertUserInRole
    @LoginID  nvarchar(50),
    @RoleName nvarchar(50),
    @AppName  nvarchar(50),
    @AddedBy  nvarchar(50) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @UserID int = (SELECT UserID FROM dbo.Login WHERE LoginID = @LoginID);
    DECLARE @AppID  int = (SELECT ApplicationID FROM dbo.Applications WHERE Name = @AppName);
    DECLARE @RoleID int = (SELECT RoleID FROM dbo.Roles WHERE Role = @RoleName);
    IF @UserID IS NULL OR @AppID IS NULL OR @RoleID IS NULL
    BEGIN
        RAISERROR('usp_insertUserInRole: unknown login, application or role (%s / %s / %s)', 16, 1, @LoginID, @AppName, @RoleName);
        RETURN;
    END
    IF NOT EXISTS (SELECT 1 FROM dbo.ApplicationRoles WHERE ApplicationID = @AppID AND RoleID = @RoleID)
        INSERT dbo.ApplicationRoles (ApplicationID, RoleID) VALUES (@AppID, @RoleID);
    IF EXISTS (SELECT 1 FROM dbo.Permissions WHERE UserID = @UserID AND ApplicationID = @AppID AND RoleID = @RoleID)
        UPDATE dbo.Permissions SET Inactive = 0, AddedBy = @AddedBy, AddedDate = GETDATE()
        WHERE UserID = @UserID AND ApplicationID = @AppID AND RoleID = @RoleID;
    ELSE
        INSERT dbo.Permissions (UserID, ApplicationID, RoleID, AddedBy) VALUES (@UserID, @AppID, @RoleID, @AddedBy);
END
GO
CREATE OR ALTER PROCEDURE dbo.usp_deleteUserFromGroup
    @LoginID   nvarchar(50),
    @RoleName  nvarchar(50),
    @AppName   nvarchar(50),
    @DeletedBy nvarchar(50) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE p SET p.Inactive = 1, p.AddedBy = @DeletedBy, p.AddedDate = GETDATE()
    FROM dbo.Permissions p
    JOIN dbo.Login l        ON l.UserID = p.UserID
    JOIN dbo.Applications a ON a.ApplicationID = p.ApplicationID
    JOIN dbo.Roles r        ON r.RoleID = p.RoleID
    WHERE l.LoginID = @LoginID AND r.Role = @RoleName AND a.Name = @AppName;
END
GO
