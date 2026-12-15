/* Run after the generated extractor in a test translation unit.
 * Set up an NTFS owner who can edit the DACL but cannot take ownership. */
static int private_access(const char *name, PSID user) {
    PSECURITY_DESCRIPTOR sd = NULL;
    SECURITY_DESCRIPTOR_CONTROL control;
    DWORD revision, status;
    PACL acl = NULL;
    PSID owner = NULL;
    BYTE system[SECURITY_MAX_SID_SIZE];
    DWORD length = sizeof(system);
    unsigned int i, seen = 0;
    HANDLE file = CreateFileA(name, READ_CONTROL, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL,
        OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
    if (file == INVALID_HANDLE_VALUE) return 0;
    status = GetSecurityInfo(file, SE_FILE_OBJECT, OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
        &owner, NULL, &acl, NULL, &sd);
    CloseHandle(file);
    if (status != ERROR_SUCCESS || !owner || !EqualSid(owner, user) || !acl || acl->AceCount != 2
        || !GetSecurityDescriptorControl(sd, &control, &revision) || !(control & SE_DACL_PROTECTED)
        || !CreateWellKnownSid(WinLocalSystemSid, NULL, system, &length)) return 0;
    for (i = 0; i < 2; ++i) {
        ACCESS_ALLOWED_ACE *ace;
        if (!GetAce(acl, i, (void **)&ace) || ace->Header.AceType != ACCESS_ALLOWED_ACE_TYPE
            || (ace->Mask & FILE_ALL_ACCESS) != FILE_ALL_ACCESS) return 0;
        if (EqualSid(&ace->SidStart, user)) seen |= 1;
        if (EqualSid(&ace->SidStart, system)) seen |= 2;
    }
    LocalFree(sd);
    return seen == 3;
}

int main(int argc, char **argv) {
    BYTE buffer[512];
    TOKEN_USER *user = (TOKEN_USER *)buffer;
    DWORD count;
    HANDLE token, file;
    LPSTR sid;
    SECURITY_ATTRIBUTES sa;
    char descriptor[1024], base[4096], target[4096];
    int n;
    TOKEN_PRIVILEGES privileges;
    const char *rights[] = {"SeTakeOwnershipPrivilege", "SeBackupPrivilege", "SeRestorePrivilege"};
    unsigned int i;
    if (argc != 3) return 10;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY | TOKEN_ADJUST_PRIVILEGES, &token)) return 11;
    /* SSH can give an administrator these privileges even with a deny ACE.
     * Disable them only in this fixture's process before checking access. */
    privileges.PrivilegeCount = 1;
    privileges.Privileges[0].Attributes = 0;
    for (i = 0; i < sizeof(rights) / sizeof(rights[0]); ++i) {
        if (!LookupPrivilegeValueA(NULL, rights[i], &privileges.Privileges[0].Luid)
            || !AdjustTokenPrivileges(token, FALSE, &privileges, 0, NULL, NULL)) return 26;
    }
    if (!GetTokenInformation(token, TokenUser, user, sizeof(buffer), &count)) return 12;
    CloseHandle(token);
    if (!ConvertSidToStringSidA(user->User.Sid, &sid)) return 13;
    n = snprintf(descriptor, sizeof(descriptor), "O:%sD:P(D;;WO;;;%s)(A;;FA;;;%s)", sid, sid, sid);
    LocalFree(sid);
    if (n < 0 || (size_t)n >= sizeof(descriptor)) return 14;
    memset(&sa, 0, sizeof(sa));
    sa.nLength = sizeof(sa);
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorA(
            descriptor, SDDL_REVISION_1, &sa.lpSecurityDescriptor, NULL)) return 15;
    if (luai_join(base, sizeof(base), argv[1], "luainstaller-onefile") != 0
        || luai_join(target, sizeof(target), argv[1], "pinned.bin") != 0) return 16;
    if (!strcmp(argv[2], "setup")) {
        if (!CreateDirectoryA(base, &sa)) return 17;
        file = CreateFileA(base, READ_CONTROL | WRITE_DAC, FILE_SHARE_READ | FILE_SHARE_WRITE,
            NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
        if (file == INVALID_HANDLE_VALUE) return 18;
        CloseHandle(file);
        file = CreateFileA(base, WRITE_OWNER, FILE_SHARE_READ | FILE_SHARE_WRITE,
            NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
        if (file != INVALID_HANDLE_VALUE || GetLastError() != ERROR_ACCESS_DENIED) return 19;
    } else if (!strcmp(argv[2], "export")) {
        char *args[] = {argv[0], "--luainstaller-extract", argv[1], NULL};
        LocalFree(sa.lpSecurityDescriptor);
        return luai_extractor_entrypoint(3, args);
    } else {
        struct luai_pinned_objects pins = {NULL, 0, 0};
        if (!private_access(base, user->User.Sid)) return 20;
        file = CreateFileA(target, GENERIC_WRITE, 0, &sa, CREATE_NEW, 0, NULL);
        if (file == INVALID_HANDLE_VALUE || !WriteFile(file, "abc", 3, &count, NULL) || count != 3) return 21;
        CloseHandle(file);
        if (luai_pin_matching_file(target, (const unsigned char *)"abc", 3, &pins) != 1) return 22;
        if (DeleteFileA(target)) return 23;
        luai_close_pins(&pins);
        if (!private_access(target, user->User.Sid)) return 24;
        /* A read-only security handle cannot install the protected DACL. */
        file = CreateFileA(target, READ_CONTROL, FILE_SHARE_READ, NULL, OPEN_EXISTING, 0, NULL);
        if (file == INVALID_HANDLE_VALUE || luai_harden_private_handle(file) == 0) return 25;
        CloseHandle(file);
        /* Exercise the foreign-owner rejection without changing the owner
         * of any filesystem object or requiring take-ownership rights. */
        {
            BYTE other[SECURITY_MAX_SID_SIZE];
            DWORD size = sizeof(other);
            if (!CreateWellKnownSid(WinLocalSystemSid, NULL, other, &size)) return 27;
            luai_user_sid = other;
            if (luai_pin_matching_file(target, (const unsigned char *)"abc", 3, &pins) != -1) return 28;
            luai_user_sid = NULL;
        }
        luai_close_pins(&pins);
    }
    LocalFree(sa.lpSecurityDescriptor);
    return 0;
}
