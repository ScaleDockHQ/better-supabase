export type Json =
  | string
  | number
  | boolean
  | null
  | { [key: string]: Json | undefined }
  | Json[]

export type Database = {
  // Allows to automatically instantiate createClient with right options
  // instead of createClient<Database, { PostgrestVersion: 'XX' }>(URL, KEY)
  __InternalSupabase: {
    PostgrestVersion: "13"
  }
  public: {
    Tables: {
      change_requests: {
        Row: {
          created_at: string
          id: string
          organization_id: string
          status: string | null
          title: string
          updated_at: string
        }
        ComputedFields: never
        Insert: {
          created_at?: string
          id?: string
          organization_id: string
          status?: string | null
          title: string
          updated_at?: string
        }
        Update: {
          created_at?: string
          id?: string
          organization_id?: string
          status?: string | null
          title?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "change_requests_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      client_notes: {
        Row: {
          birth_date: string | null
          client_name: string
          created_at: string
          diagnosis: string | null
          id: string
          organization_id: string
          updated_at: string
        }
        ComputedFields: never
        Insert: {
          birth_date?: string | null
          client_name: string
          created_at?: string
          diagnosis?: string | null
          id?: string
          organization_id: string
          updated_at?: string
        }
        Update: {
          birth_date?: string | null
          client_name?: string
          created_at?: string
          diagnosis?: string | null
          id?: string
          organization_id?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "client_notes_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      contacts: {
        Row: {
          created_at: string
          email: string
          email_domain: string | null
          full_name: string | null
          id: string
          organization_id: string
          updated_at: string
        }
        ComputedFields: never
        Insert: {
          created_at?: string
          email: string
          email_domain?: never
          full_name?: string | null
          id?: string
          organization_id: string
          updated_at?: string
        }
        Update: {
          created_at?: string
          email?: string
          email_domain?: never
          full_name?: string | null
          id?: string
          organization_id?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "contacts_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      customer_tags: {
        Row: {
          created_at: string
          customer_id: string
          organization_id: string
          tag_id: string
        }
        ComputedFields: never
        Insert: {
          created_at?: string
          customer_id: string
          organization_id: string
          tag_id: string
        }
        Update: {
          created_at?: string
          customer_id?: string
          organization_id?: string
          tag_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "customer_tags_customer_id_fkey"
            columns: ["customer_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "customers"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "customer_tags_customer_id_fkey"
            columns: ["customer_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "customers_with_owner"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "customer_tags_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "customer_tags_tag_id_fkey"
            columns: ["tag_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "tags"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      customers: {
        Row: {
          archived_at: string | null
          created_at: string
          created_by: string | null
          id: string
          kvk: string | null
          logo_path: string | null
          metadata: NonNullable<Json>
          name: string
          organization_id: string
          owner_team_id: string | null
          primary_contact_id: string | null
          status: string
          updated_at: string
          updated_by: string | null
        }
        ComputedFields: never
        Insert: {
          archived_at?: string | null
          created_at?: string
          created_by?: string | null
          id?: string
          kvk?: string | null
          logo_path?: string | null
          metadata?: NonNullable<Json>
          name: string
          organization_id: string
          owner_team_id?: string | null
          primary_contact_id?: string | null
          status?: string
          updated_at?: string
          updated_by?: string | null
        }
        Update: {
          archived_at?: string | null
          created_at?: string
          created_by?: string | null
          id?: string
          kvk?: string | null
          logo_path?: string | null
          metadata?: NonNullable<Json>
          name?: string
          organization_id?: string
          owner_team_id?: string | null
          primary_contact_id?: string | null
          status?: string
          updated_at?: string
          updated_by?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "customers_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "customers_primary_contact_id_fkey"
            columns: ["primary_contact_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "contacts"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      locations: {
        Row: {
          city: string | null
          created_at: string
          customer_id: string
          id: string
          is_primary: boolean
          label: string
          organization_id: string
          updated_at: string
        }
        ComputedFields: never
        Insert: {
          city?: string | null
          created_at?: string
          customer_id: string
          id?: string
          is_primary?: boolean
          label: string
          organization_id: string
          updated_at?: string
        }
        Update: {
          city?: string | null
          created_at?: string
          customer_id?: string
          id?: string
          is_primary?: boolean
          label?: string
          organization_id?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "locations_customer_id_fkey"
            columns: ["customer_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "customers"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "locations_customer_id_fkey"
            columns: ["customer_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "customers_with_owner"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "locations_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      memberships: {
        Row: {
          created_at: string
          last_used_at: string | null
          organization_id: string
          role: string
          updated_at: string
          user_id: string
        }
        ComputedFields: never
        Insert: {
          created_at?: string
          last_used_at?: string | null
          organization_id: string
          role: string
          updated_at?: string
          user_id: string
        }
        Update: {
          created_at?: string
          last_used_at?: string | null
          organization_id?: string
          role?: string
          updated_at?: string
          user_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "memberships_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      notes: {
        Row: {
          attachments: Json | null
          body: string
          created_at: string
          customer_id: string
          embedding: string | null
          id: number
          kind: Database["public"]["Enums"]["note_kind"]
          organization_id: string
          updated_at: string
        }
        ComputedFields: never
        Insert: {
          attachments?: Json | null
          body: string
          created_at?: string
          customer_id: string
          embedding?: string | null
          id?: never
          kind?: Database["public"]["Enums"]["note_kind"]
          organization_id: string
          updated_at?: string
        }
        Update: {
          attachments?: Json | null
          body?: string
          created_at?: string
          customer_id?: string
          embedding?: string | null
          id?: never
          kind?: Database["public"]["Enums"]["note_kind"]
          organization_id?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "notes_customer_id_fkey"
            columns: ["customer_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "customers"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "notes_customer_id_fkey"
            columns: ["customer_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "customers_with_owner"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "notes_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      organizations: {
        Row: {
          brand: string | null
          created_at: string
          id: string
          name: string
          slug: string
          updated_at: string
        }
        ComputedFields: never
        Insert: {
          brand?: string | null
          created_at?: string
          id?: string
          name: string
          slug: string
          updated_at?: string
        }
        Update: {
          brand?: string | null
          created_at?: string
          id?: string
          name?: string
          slug?: string
          updated_at?: string
        }
        Relationships: []
      }
      plan_features: {
        Row: {
          feature_key: string
          included: boolean
          plan_key: string
          value: Json | null
        }
        ComputedFields: never
        Insert: {
          feature_key: string
          included?: boolean
          plan_key: string
          value?: Json | null
        }
        Update: {
          feature_key?: string
          included?: boolean
          plan_key?: string
          value?: Json | null
        }
        Relationships: [
          {
            foreignKeyName: "plan_features_plan_key_fkey"
            columns: ["plan_key"]
            isOneToOne: false
            referencedRelation: "plans"
            referencedColumns: ["key"]
          },
        ]
      }
      plans: {
        Row: {
          currency: string
          key: string
          name: string
          position: number
          price_cents: number
        }
        ComputedFields: never
        Insert: {
          currency?: string
          key: string
          name: string
          position?: number
          price_cents?: number
        }
        Update: {
          currency?: string
          key?: string
          name?: string
          position?: number
          price_cents?: number
        }
        Relationships: []
      }
      projects: {
        Row: {
          budget_minor: number
          created_at: string
          currency: string
          deleted_at: string | null
          id: string
          internal_notes: string | null
          label_id: string | null
          lead_id: string | null
          name: string
          organization_id: string
          updated_at: string
        }
        ComputedFields: never
        Insert: {
          budget_minor?: number
          created_at?: string
          currency?: string
          deleted_at?: string | null
          id?: string
          internal_notes?: string | null
          label_id?: string | null
          lead_id?: string | null
          name: string
          organization_id: string
          updated_at?: string
        }
        Update: {
          budget_minor?: number
          created_at?: string
          currency?: string
          deleted_at?: string | null
          id?: string
          internal_notes?: string | null
          label_id?: string | null
          lead_id?: string | null
          name?: string
          organization_id?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "projects_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      saved_views: {
        Row: {
          created_at: string
          filters: NonNullable<Json>
          id: string
          name: string
          updated_at: string
          user_id: string | null
        }
        ComputedFields: never
        Insert: {
          created_at?: string
          filters?: NonNullable<Json>
          id?: string
          name: string
          updated_at?: string
          user_id?: string | null
        }
        Update: {
          created_at?: string
          filters?: NonNullable<Json>
          id?: string
          name?: string
          updated_at?: string
          user_id?: string | null
        }
        Relationships: []
      }
      subscriptions: {
        Row: {
          current_period_end: string | null
          organization_id: string
          plan_key: string
          status: string
          updated_at: string
        }
        ComputedFields: never
        Insert: {
          current_period_end?: string | null
          organization_id: string
          plan_key: string
          status?: string
          updated_at?: string
        }
        Update: {
          current_period_end?: string | null
          organization_id?: string
          plan_key?: string
          status?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "subscriptions_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: true
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "subscriptions_plan_key_fkey"
            columns: ["plan_key"]
            isOneToOne: false
            referencedRelation: "plans"
            referencedColumns: ["key"]
          },
        ]
      }
      tags: {
        Row: {
          color: string
          created_at: string
          id: string
          name: string
          organization_id: string
          updated_at: string
        }
        ComputedFields: never
        Insert: {
          color?: string
          created_at?: string
          id?: string
          name: string
          organization_id: string
          updated_at?: string
        }
        Update: {
          color?: string
          created_at?: string
          id?: string
          name?: string
          organization_id?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "tags_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      tasks: {
        Row: {
          assignee_id: string | null
          created_at: string
          due_on: string | null
          id: string
          organization_id: string
          project_id: string
          rank: string
          starts_on: string | null
          status: string
          title: string
          updated_at: string
        }
        ComputedFields: never
        Insert: {
          assignee_id?: string | null
          created_at?: string
          due_on?: string | null
          id?: string
          organization_id: string
          project_id: string
          rank?: string
          starts_on?: string | null
          status?: string
          title: string
          updated_at?: string
        }
        Update: {
          assignee_id?: string | null
          created_at?: string
          due_on?: string | null
          id?: string
          organization_id?: string
          project_id?: string
          rank?: string
          starts_on?: string | null
          status?: string
          title?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "tasks_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "tasks_project_id_fkey"
            columns: ["organization_id", "project_id"]
            isOneToOne: false
            referencedRelation: "projects"
            referencedColumns: ["organization_id", "id"]
          },
          {
            foreignKeyName: "tasks_project_id_fkey"
            columns: ["organization_id", "project_id"]
            isOneToOne: false
            referencedRelation: "projects_view"
            referencedColumns: ["organization_id", "id"]
          },
        ]
      }
    }
    Views: {
      customers_with_owner: {
        Row: {
          id: string
          name: string
          organization_id: string
          owner_team_id: string | null
          owner_team_name: string | null
          status: string
        }
        ComputedFields: never
        Relationships: [
          {
            foreignKeyName: "customers_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      projects_view: {
        Row: {
          budget_minor: number
          created_at: string
          currency: string
          deleted_at: string | null
          done_tasks: number | null
          id: string
          label_id: string | null
          lead_id: string | null
          name: string
          next_due_on: string | null
          open_tasks: number | null
          organization_id: string
          updated_at: string
        }
        ComputedFields: never
        Relationships: [
          {
            foreignKeyName: "projects_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      tasks_view: {
        Row: {
          assignee_id: string | null
          created_at: string
          due_on: string | null
          id: string
          organization_id: string
          project_id: string
          project_name: string | null
          rank: string
          starts_on: string | null
          status: string
          title: string
          updated_at: string
        }
        ComputedFields: never
        Relationships: [
          {
            foreignKeyName: "tasks_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "tasks_project_id_fkey"
            columns: ["organization_id", "project_id"]
            isOneToOne: false
            referencedRelation: "projects"
            referencedColumns: ["organization_id", "id"]
          },
          {
            foreignKeyName: "tasks_project_id_fkey"
            columns: ["organization_id", "project_id"]
            isOneToOne: false
            referencedRelation: "projects_view"
            referencedColumns: ["organization_id", "id"]
          },
        ]
      }
    }
    Functions: {
      app_table_set: {
        Args: {
          args: Json
          subject_id: string
          subject_type: string
          tenant: string
        }
        Returns: undefined
      }
      client_notes_reveal: {
        Args: { ids: string[] }
        Returns: {
          birth_date: string
          diagnosis: string
          id: string
        }[]
      }
      customer_note_counts: {
        Args: { p_customer_ids?: string[] }
        Returns: {
          customer_id: string
          last_note_at: string
          note_count: number
        }[]
      }
      customers_by_status: {
        Args: { p_limit?: number; p_status: string }
        Returns: {
          archived_at: string | null
          created_at: string
          created_by: string | null
          id: string
          kvk: string | null
          logo_path: string | null
          metadata: NonNullable<Json>
          name: string
          organization_id: string
          owner_team_id: string | null
          primary_contact_id: string | null
          status: string
          updated_at: string
          updated_by: string | null
        }[]
        SetofOptions: {
          from: "*"
          to: "customers"
          isOneToOne: false
          isSetofReturn: true
        }
      }
      import_customer: {
        Args: { item: Json; run: string; subject_id: string }
        Returns: Json
      }
      import_customer_batch: {
        Args: { items: Json; run: string }
        Returns: Json
      }
      import_customer_note: {
        Args: { item: Json; run: string; subject_id: string }
        Returns: Json
      }
      import_customer_updated_at: {
        Args: { subject_id: string }
        Returns: string
      }
      island_counts: { Args: { args: Json }; Returns: Json }
      my_organizations: {
        Args: {
          after_id?: string
          after_last_used_at?: string
          after_name?: string
          page_size?: number
        }
        Returns: {
          id: string
          last_used_at: string
          name: string
          plan: string
          role: string
          slug: string
        }[]
      }
      my_profile: {
        Args: Record<PropertyKey, never>
        Returns: {
          avatar_path: string
          avatar_url: string
          email: string
          full_name: string
          username: string
        }[]
      }
      organization_invitations: {
        Args: { organization: string }
        Returns: {
          created_at: string
          email: string
          expires_at: string
          id: string
          invited_by: string
          role: string
        }[]
      }
      organization_members: {
        Args: { organization: string }
        Returns: {
          avatar_path: string
          avatar_url: string
          email: string
          full_name: string
          joined_at: string
          role: string
          user_id: string
        }[]
      }
      rs_finance_overview: { Args: { p: Json }; Returns: Json }
      rs_pipeline_overview: { Args: { p: Json }; Returns: Json }
      rs_workspace_summary: { Args: { p: Json }; Returns: Json }
      search_notes: {
        Args: { ef_search?: number; k?: number; query: string }
        Returns: {
          attachments: Json | null
          body: string
          created_at: string
          customer_id: string
          embedding: string | null
          id: number
          kind: Database["public"]["Enums"]["note_kind"]
          organization_id: string
          updated_at: string
        }[]
        SetofOptions: {
          from: "*"
          to: "notes"
          isOneToOne: false
          isSetofReturn: true
        }
      }
      search_notes_scores: {
        Args: { ef_search?: number; k?: number; query: string }
        Returns: {
          id: Json
          rank: number
          score: number
        }[]
      }
      set_my_avatar_path: { Args: { avatar_path: string }; Returns: undefined }
      shell_bootstrap: { Args: { args: Json }; Returns: Json }
      update_my_profile: { Args: { full_name: string }; Returns: undefined }
      work_bulk_state: {
        Args: {
          args: Json
          subject_id: string
          subject_type: string
          tenant: string
        }
        Returns: undefined
      }
    }
    Enums: {
      note_kind: "call" | "meeting" | "email"
    }
    CompositeTypes: {
      [_ in never]: never
    }
  }
}

type DatabaseWithoutInternals = Omit<Database, "__InternalSupabase">

type DefaultSchema = DatabaseWithoutInternals[Extract<keyof Database, "public">]

export type Tables<
  DefaultSchemaTableNameOrOptions extends
    | keyof (DefaultSchema["Tables"] & DefaultSchema["Views"])
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends (DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof (DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
        DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Views"])
    : never) = never,
> = DefaultSchemaTableNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? (DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
      DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Views"])[TableName] extends {
      Row: infer R
    }
    ? R
    : never
  : DefaultSchemaTableNameOrOptions extends keyof (DefaultSchema["Tables"] &
        DefaultSchema["Views"])
    ? (DefaultSchema["Tables"] &
        DefaultSchema["Views"])[DefaultSchemaTableNameOrOptions] extends {
        Row: infer R
      }
      ? R
      : never
    : never

export type TablesInsert<
  DefaultSchemaTableNameOrOptions extends
    | keyof DefaultSchema["Tables"]
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends (DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never) = never,
> = DefaultSchemaTableNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"][TableName] extends {
      Insert: infer I
    }
    ? I
    : never
  : DefaultSchemaTableNameOrOptions extends keyof DefaultSchema["Tables"]
    ? DefaultSchema["Tables"][DefaultSchemaTableNameOrOptions] extends {
        Insert: infer I
      }
      ? I
      : never
    : never

export type TablesUpdate<
  DefaultSchemaTableNameOrOptions extends
    | keyof DefaultSchema["Tables"]
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends (DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never) = never,
> = DefaultSchemaTableNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"][TableName] extends {
      Update: infer U
    }
    ? U
    : never
  : DefaultSchemaTableNameOrOptions extends keyof DefaultSchema["Tables"]
    ? DefaultSchema["Tables"][DefaultSchemaTableNameOrOptions] extends {
        Update: infer U
      }
      ? U
      : never
    : never

export type Enums<
  DefaultSchemaEnumNameOrOptions extends
    | keyof DefaultSchema["Enums"]
    | { schema: keyof DatabaseWithoutInternals },
  EnumName extends (DefaultSchemaEnumNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"]
    : never) = never,
> = DefaultSchemaEnumNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"][EnumName]
  : DefaultSchemaEnumNameOrOptions extends keyof DefaultSchema["Enums"]
    ? DefaultSchema["Enums"][DefaultSchemaEnumNameOrOptions]
    : never

export type CompositeTypes<
  PublicCompositeTypeNameOrOptions extends
    | keyof DefaultSchema["CompositeTypes"]
    | { schema: keyof DatabaseWithoutInternals },
  CompositeTypeName extends (PublicCompositeTypeNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"]
    : never) = never,
> = PublicCompositeTypeNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"][CompositeTypeName]
  : PublicCompositeTypeNameOrOptions extends keyof DefaultSchema["CompositeTypes"]
    ? DefaultSchema["CompositeTypes"][PublicCompositeTypeNameOrOptions]
    : never

export const Constants = {
  public: {
    Enums: {
      note_kind: ["call", "meeting", "email"],
    },
  },
} as const
